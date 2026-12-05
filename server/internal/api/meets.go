package api

import (
	"context"
	"errors"
	"net/http"
	"time"
	_ "time/tzdata" // recurring meets compute the next date in the host's zone

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"

	"waypoints/server/internal/app"
	"waypoints/server/internal/auth"
	"waypoints/server/internal/geo"
	"waypoints/server/internal/push"
	"waypoints/server/internal/wire"
)

// registerMeets mounts the meet endpoints and the meet sweeps.
func (s *Service) registerMeets(a *app.App) {
	a.Mux.HandleFunc("POST /v1/meets", Authed(s.auth, s.createMeet))
	a.Mux.HandleFunc("PATCH /v1/meets/{id}", Authed(s.auth, s.updateMeet))
	a.Mux.HandleFunc("DELETE /v1/meets/{id}", Authed(s.auth, s.cancelMeet))
	a.Go("meet-checkins", func(ctx context.Context) { every(ctx, 2*time.Minute, s.recordCheckins) })
	a.Go("meet-series", func(ctx context.Context) { every(ctx, time.Minute, s.spawnSeries) })
	a.Go("meet-choice", func(ctx context.Context) { every(ctx, time.Minute, s.settleChoice) })
	a.Go("meet-waitlist", func(ctx context.Context) { every(ctx, 15*time.Second, s.pushPromotions) })
}

// every runs fn every d until ctx ends.
func every(ctx context.Context, d time.Duration, fn func(context.Context)) {
	t := time.NewTicker(d)
	defer t.Stop()
	for {
		select {
		case <-ctx.Done():
			return
		case <-t.C:
			fn(ctx)
		}
	}
}

// settleChoice settles people's choice (MEET-14) for meets that have ended: the database
// function picks the winner and adds the line to the winning car's timeline.
func (s *Service) settleChoice(ctx context.Context) {
	if pool := s.store.Pool(); pool != nil {
		if _, err := pool.Exec(ctx, `select public.settle_peoples_choice()`); err != nil {
			s.log.Warn("peoples choice settle", "err", err)
		}
	}
}

// pushPromotions pushes "a spot opened up" to people the database moved from a meet's waitlist
// to Going (MEET-15). The promotion and its Activity row are written by the database
// (promote_waitlist); deleting the meet_promotions row hands each push to one node, once.
func (s *Service) pushPromotions(ctx context.Context) {
	pool := s.store.Pool()
	if pool == nil {
		return
	}
	rows, err := pool.Query(ctx, `delete from public.meet_promotions p using public.meets m
		where m.id = p.meet_id returning p.user_id::text, m.id::text, m.title`)
	if err != nil {
		s.log.Warn("meet waitlist promotions", "err", err)
		return
	}
	for rows.Next() {
		var user, meet, title string
		if rows.Scan(&user, &meet, &title) == nil {
			go s.push.Send(context.WithoutCancel(ctx), []string{user}, push.Note{Kind: push.MeetReminders, Title: title,
				Body: "A spot opened up. You're going.", URL: "waypoints://meet/" + meet, Recorded: true})
		}
	}
	rows.Close()
	if err := rows.Err(); err != nil {
		s.log.Warn("rows iteration", "err", err)
	}
}

// recordCheckins records a check-in for every Going RSVP within 200 m of a meet while it is on.
// It reads positions only from this node's memory and writes no coordinates.
func (s *Service) recordCheckins(ctx context.Context) {
	pool := s.store.Pool()
	if pool == nil {
		return
	}
	rows, err := pool.Query(ctx, `select m.id::text, st_y(m.geom::geometry), st_x(m.geom::geometry), r.user_id::text
		from public.meets m join public.meet_rsvps r on r.meet_id = m.id
		where m.cancelled_at is null and m.starts_at <= now() and m.ends_at > now() and r.status = 'going'
		  and not exists (select 1 from public.meet_checkins c where c.meet_id = m.id and c.user_id = r.user_id)`)
	if err != nil {
		s.log.Warn("meet checkins", "err", err)
		return
	}
	type hit struct{ meet, user string }
	var hits []hit
	for rows.Next() {
		var meet, user string
		var lat, lng float64
		if rows.Scan(&meet, &lat, &lng, &user) != nil {
			continue
		}
		if la, ln, ok := s.ws.LastFix(user); ok && geo.DistanceM(la, ln, geo.E7(lat), geo.E7(lng)) <= 200 {
			hits = append(hits, hit{meet, user})
		}
	}
	rows.Close()
	if err := rows.Err(); err != nil {
		s.log.Warn("rows iteration", "err", err)
	}
	for _, h := range hits {
		if _, err := pool.Exec(ctx, `insert into public.meet_checkins (meet_id, user_id) values ($1, $2) on conflict do nothing`, h.meet, h.user); err != nil {
			s.log.Warn("meet checkin insert", "err", err)
		}
	}
}

// MARK: recurring meets (MEET-12)

var recurrences = map[string]bool{"weekly": true, "biweekly": true, "monthly": true}

// nextStart is the start of the occurrence after t: a week or two later, or the same
// weekday of the same week of next month (the last such weekday when that month has no fifth).
// Wall-clock time is kept in loc, so a series does not drift an hour across daylight saving.
func nextStart(t time.Time, rule string, loc *time.Location) time.Time {
	t = t.In(loc)
	switch rule {
	case "weekly":
		return t.AddDate(0, 0, 7)
	case "biweekly":
		return t.AddDate(0, 0, 14)
	}
	nth := (t.Day() - 1) / 7
	first := time.Date(t.Year(), t.Month()+1, 1, t.Hour(), t.Minute(), t.Second(), 0, loc)
	offset := (int(t.Weekday()) - int(first.Weekday()) + 7) % 7
	d := first.AddDate(0, 0, offset+7*nth)
	if d.Month() != first.Month() {
		d = d.AddDate(0, 0, -7)
	}
	return d
}

// spawnSeries creates the next occurrence of every recurring meet that has ended and has no
// later occurrence yet. RSVPs do not carry over; people who checked in at the one that ended
// are told once.
func (s *Service) spawnSeries(ctx context.Context) {
	pool := s.store.Pool()
	if pool == nil {
		return
	}
	rows, err := pool.Query(ctx, `select `+meetCols+`, time_zone from public.meets m
		where m.recurrence is not null and m.ends_at <= now()
		  and not exists (select 1 from public.meets n where n.series_id = m.series_id and n.starts_at > m.starts_at)
		limit 100`)
	if err != nil {
		s.log.Warn("meet series", "err", err)
		return
	}
	type ended struct {
		m  meetJSON
		tz *string
	}
	var due []ended
	for rows.Next() {
		var e ended
		var err error
		e.m, err = scanMeetWith(rows, &e.tz)
		if err == nil && e.m.Recurrence != nil {
			due = append(due, e)
		}
	}
	rows.Close()
	if err := rows.Err(); err != nil {
		s.log.Warn("rows iteration", "err", err)
	}
	for _, e := range due {
		s.spawnNext(ctx, pool, e.m, e.tz)
	}
}

// zone is the meet's IANA zone, or UTC for a meet saved without one.
func zone(tz *string) *time.Location {
	if tz == nil {
		return time.UTC
	}
	loc, err := time.LoadLocation(*tz)
	if err != nil { // rows written before time_zone was validated
		return time.UTC
	}
	return loc
}

func (s *Service) spawnNext(ctx context.Context, pool *pgxpool.Pool, old meetJSON, tz *string) {
	loc := zone(tz)
	length := old.EndsAt.Sub(old.StartsAt)
	start := nextStart(old.StartsAt, *old.Recurrence, loc)
	for !start.Add(length).After(time.Now()) { // the gateway was down through whole occurrences
		start = nextStart(start, *old.Recurrence, loc)
	}
	m, err := scanMeet(pool.QueryRow(ctx, `insert into public.meets
		(host_id, title, kind, geom, h3_r7, place_name, starts_at, ends_at, details, visibility, team_id,
		 recurrence, series_id, time_zone, dest_lat, dest_lng, dest_name, road_id, capacity)
		select host_id, title, kind, geom, h3_r7, place_name, $2, $3, details, visibility, team_id,
		       recurrence, series_id, time_zone, dest_lat, dest_lng, dest_name, road_id, capacity
		from public.meets where id = $1
		on conflict (series_id, starts_at) do nothing
		returning `+meetCols, old.ID, start, start.Add(length)))
	if errors.Is(err, pgx.ErrNoRows) {
		return // another node made it first
	}
	if err != nil {
		s.log.Warn("meet series insert", "err", err)
		return
	}
	if m.Visibility == "public" {
		s.publishMeet(m, wire.MapEvent_UPSERT)
	}
	rows, err := pool.Query(ctx, `select user_id::text from public.meet_checkins where meet_id = $1`, old.ID)
	if err != nil {
		s.log.Warn("meet series checkins", "err", err)
		return
	}
	var ids []string
	for rows.Next() {
		var id string
		if rows.Scan(&id) == nil {
			ids = append(ids, id)
		}
	}
	rows.Close()
	if err := rows.Err(); err != nil {
		s.log.Warn("rows iteration", "err", err)
	}
	go s.push.Send(context.WithoutCancel(ctx), ids, push.Note{Kind: push.MeetReminders, Title: m.Title,
		Body: "The next one is " + start.In(loc).Format("Mon Jan 2, 3:04 PM") + ".", URL: "waypoints://meet/" + m.ID,
		ActorID: m.HostID, Dedupe: "meet-next:" + m.ID})
}

// MARK: meets

type destJSON struct {
	Lat  float64 `json:"lat"`
	Lng  float64 `json:"lng"`
	Name string  `json:"name"`
}

type meetBody struct {
	Title       string    `json:"title"`
	Kind        string    `json:"kind"`
	Lat         float64   `json:"lat"`
	Lng         float64   `json:"lng"`
	PlaceName   string    `json:"place_name"`
	StartsAt    time.Time `json:"starts_at"`
	EndsAt      time.Time `json:"ends_at"`
	Details     string    `json:"details"`
	Visibility  string    `json:"visibility"`
	TeamID      *string   `json:"team_id"`
	Recurrence  *string   `json:"recurrence"`  // weekly, biweekly, monthly; null for a one-off
	TimeZone    *string   `json:"time_zone"`   // IANA name the series repeats in
	Destination *destJSON `json:"destination"` // where a cruise rolls out to
	RoadID      *string   `json:"road_id"`     // the saved road a cruise drives (MEET-13)
	Capacity    *int      `json:"capacity"`    // the most cars Going; null for no cap (MEET-15)
}

var (
	meetKinds        = map[string]bool{"meet": true, "cruise": true, "hangout": true, "track_day": true, "show": true}
	meetVisibilities = map[string]bool{"public": true, "friends": true, "team": true}
)

// validTimeZone accepts IANA names only; "" and "Local" would load the host's zone.
func validTimeZone(tz string) bool {
	if tz == "" || tz == "Local" || n(tz) > 64 {
		return false
	}
	_, err := time.LoadLocation(tz)
	return err == nil
}

func (b meetBody) validate() string {
	switch {
	case n(b.Title) < 1 || n(b.Title) > 50:
		return "title"
	case !meetKinds[b.Kind]:
		return "kind"
	case !ValidCoord(b.Lat, b.Lng):
		return "location"
	case n(b.PlaceName) > 80, n(b.Details) > 500:
		return "text"
	case b.StartsAt.IsZero():
		return "starts_at"
	case !b.EndsAt.After(b.StartsAt):
		return "ends_at"
	case !meetVisibilities[b.Visibility]:
		return "visibility"
	case (b.Visibility == "team") != (b.TeamID != nil), b.TeamID != nil && !auth.IsUUID(*b.TeamID):
		return "team_id"
	case b.Recurrence != nil && !recurrences[*b.Recurrence]:
		return "recurrence"
	case b.TimeZone != nil && !validTimeZone(*b.TimeZone):
		return "time_zone"
	case b.Destination != nil && (!ValidCoord(b.Destination.Lat, b.Destination.Lng) || n(b.Destination.Name) > 80):
		return "destination"
	case b.RoadID != nil && !auth.IsUUID(*b.RoadID):
		return "road_id"
	case b.Capacity != nil && (*b.Capacity < 1 || *b.Capacity > 999):
		return "capacity"
	}
	return ""
}

// destArgs splits the destination into nullable columns.
func (b meetBody) destArgs() (lat, lng *float64, name *string) {
	if d := b.Destination; d != nil {
		return &d.Lat, &d.Lng, &d.Name
	}
	return nil, nil, nil
}

func n(s string) int { return len([]rune(s)) }

type meetJSON struct {
	ID          string     `json:"id"`
	HostID      string     `json:"host_id"`
	Title       string     `json:"title"`
	Kind        string     `json:"kind"`
	Lat         float64    `json:"lat"`
	Lng         float64    `json:"lng"`
	PlaceName   string     `json:"place_name"`
	StartsAt    time.Time  `json:"starts_at"`
	EndsAt      time.Time  `json:"ends_at"`
	Details     string     `json:"details"`
	Visibility  string     `json:"visibility"`
	TeamID      *string    `json:"team_id"`
	CancelledAt *time.Time `json:"cancelled_at"`
	CreatedAt   time.Time  `json:"created_at"`
	Recurrence  *string    `json:"recurrence"`
	SeriesID    *string    `json:"series_id"`
	Destination *destJSON  `json:"destination"`
	RoadID      *string    `json:"road_id"`
	WinnerCarID *string    `json:"winner_car_id"`
	Capacity    *int       `json:"capacity"`
}

const meetCols = `id::text, host_id::text, title, kind::text, st_y(geom::geometry), st_x(geom::geometry),
	coalesce(place_name, ''), starts_at, ends_at, coalesce(details, ''), visibility::text, team_id::text, cancelled_at, created_at,
	recurrence, series_id::text, dest_lat, dest_lng, coalesce(dest_name, ''), road_id::text, winner_car_id::text, capacity`

func scanMeet(row pgx.Row) (meetJSON, error) { return scanMeetWith(row) }

// scanMeetWith scans meetCols followed by any extra columns.
func scanMeetWith(row pgx.Row, extra ...any) (meetJSON, error) {
	var m meetJSON
	var dLat, dLng *float64
	var dName string
	dest := []any{&m.ID, &m.HostID, &m.Title, &m.Kind, &m.Lat, &m.Lng, &m.PlaceName, &m.StartsAt, &m.EndsAt,
		&m.Details, &m.Visibility, &m.TeamID, &m.CancelledAt, &m.CreatedAt, &m.Recurrence, &m.SeriesID, &dLat, &dLng, &dName,
		&m.RoadID, &m.WinnerCarID, &m.Capacity}
	err := row.Scan(append(dest, extra...)...)
	if dLat != nil && dLng != nil {
		m.Destination = &destJSON{Lat: *dLat, Lng: *dLng, Name: dName}
	}
	return m, err
}

func (s *Service) publishMeet(m meetJSON, op wire.MapEvent_Op) {
	s.ws.PublishMapEvent(&wire.MapEvent{Kind: wire.MapEvent_MEET, Id: m.ID, Op: op,
		LatE7: geo.E7(m.Lat), LngE7: geo.E7(m.Lng), Subtype: m.Kind, Title: m.Title})
}

func (s *Service) canHostForTeam(ctx context.Context, pool *pgxpool.Pool, userID, teamID string) (bool, error) {
	var ok bool
	err := pool.QueryRow(ctx, `select exists (
		select 1 from public.teams t where t.id = $2 and t.owner_id = $1
		union all
		select 1 from public.team_members m join public.team_roles r on r.id = m.role_id
		where m.team_id = $2 and m.user_id = $1 and (r.permissions & 32) <> 0)`, userID, teamID).Scan(&ok)
	return ok, err
}

// teamAllowed writes 403 or 500 and returns false when the caller may not host for the body's team.
func (s *Service) teamAllowed(w http.ResponseWriter, ctx context.Context, pool *pgxpool.Pool, userID string, b meetBody) bool {
	if b.TeamID == nil {
		return true
	}
	ok, err := s.canHostForTeam(ctx, pool, userID, *b.TeamID)
	if err != nil {
		Error(w, http.StatusInternalServerError, "database error")
		return false
	}
	if !ok {
		Error(w, http.StatusForbidden, "forbidden")
	}
	return ok
}

func (s *Service) createMeet(w http.ResponseWriter, r *http.Request, c auth.Claims) {
	var b meetBody
	if Decode(r, &b) != nil {
		Error(w, http.StatusBadRequest, "bad body")
		return
	}
	if f := b.validate(); f != "" {
		Error(w, http.StatusBadRequest, f)
		return
	}
	pool := Pool(w, s.store)
	if pool == nil {
		return
	}
	ctx := r.Context()
	if !s.teamAllowed(w, ctx, pool, c.UserID, b) {
		return
	}
	var today int
	if err := pool.QueryRow(ctx, `select count(*) from public.meets where host_id = $1 and created_at > now() - interval '1 day'
		and (series_id is null or not exists (select 1 from public.meets p where p.series_id = meets.series_id and p.starts_at < meets.starts_at))`,
		c.UserID).Scan(&today); err != nil {
		// Fail closed: a failed count must not bypass the daily cap.
		Error(w, http.StatusInternalServerError, "database error")
		return
	}
	if today >= 3 {
		Error(w, http.StatusTooManyRequests, "daily meet limit")
		return
	}
	h3 := int64(geo.Cell(geo.E7(b.Lat), geo.E7(b.Lng), geo.ResCell))
	dLat, dLng, dName := b.destArgs()
	m, err := scanMeet(pool.QueryRow(ctx, `insert into public.meets
		(host_id, title, kind, geom, h3_r7, place_name, starts_at, ends_at, details, visibility, team_id,
		 recurrence, series_id, time_zone, dest_lat, dest_lng, dest_name, road_id, capacity)
		values ($1, $2, $3::public.meet_kind, st_setsrid(st_makepoint($4, $5), 4326)::geography, $6, $7, $8, $9, $10,
		        $11::public.meet_visibility, $12,
		        $13::text, case when $13::text is null then null else gen_random_uuid() end, $14, $15, $16, $17, $18::uuid, $19)
		returning `+meetCols, c.UserID, b.Title, b.Kind, b.Lng, b.Lat, h3, b.PlaceName, b.StartsAt, b.EndsAt, b.Details,
		b.Visibility, b.TeamID, b.Recurrence, b.TimeZone, dLat, dLng, dName, b.RoadID, b.Capacity))
	if err != nil {
		Error(w, http.StatusInternalServerError, "could not save meet")
		return
	}
	if b.Visibility == "public" {
		s.publishMeet(m, wire.MapEvent_UPSERT)
		go s.push.MeetNearby(context.WithoutCancel(ctx), c.UserID, m.ID, m.Title, geo.E7(m.Lat), geo.E7(m.Lng))
	}
	JSON(w, http.StatusCreated, m)
}

func (s *Service) hostMeet(w http.ResponseWriter, r *http.Request, c auth.Claims) (*pgxpool.Pool, meetJSON, bool) {
	pool := Pool(w, s.store)
	if pool == nil {
		return nil, meetJSON{}, false
	}
	m, err := scanMeet(pool.QueryRow(r.Context(), `select `+meetCols+` from public.meets where id = $1`, r.PathValue("id")))
	if errors.Is(err, pgx.ErrNoRows) {
		Error(w, http.StatusNotFound, "not found")
		return nil, m, false
	}
	if err != nil {
		Error(w, http.StatusInternalServerError, "database error")
		return nil, m, false
	}
	if m.HostID != c.UserID {
		Error(w, http.StatusForbidden, "forbidden")
		return nil, m, false
	}
	return pool, m, true
}

// meetWriteLimit bounds host edits and cancellations per user; creation has
// its own daily cap counted in Postgres.
var meetWriteLimit = app.NewLimiter(30, time.Hour)

func (s *Service) updateMeet(w http.ResponseWriter, r *http.Request, c auth.Claims) {
	if !auth.IsUUID(r.PathValue("id")) {
		Error(w, http.StatusNotFound, "not found")
		return
	}
	var b meetBody
	if Decode(r, &b) != nil {
		Error(w, http.StatusBadRequest, "bad body")
		return
	}
	if f := b.validate(); f != "" {
		Error(w, http.StatusBadRequest, f)
		return
	}
	if !meetWriteLimit.Allow(c.UserID) {
		Error(w, http.StatusTooManyRequests, "rate limited")
		return
	}
	pool, old, ok := s.hostMeet(w, r, c)
	if !ok {
		return
	}
	if old.CancelledAt != nil {
		// An edit would put a cancelled meet back on the map.
		Error(w, http.StatusConflict, "cancelled")
		return
	}
	ctx := r.Context()
	if !s.teamAllowed(w, ctx, pool, c.UserID, b) {
		return
	}
	h3 := int64(geo.Cell(geo.E7(b.Lat), geo.E7(b.Lng), geo.ResCell))
	dLat, dLng, dName := b.destArgs()
	m, err := scanMeet(pool.QueryRow(ctx, `update public.meets set title = $2, kind = $3::public.meet_kind,
		geom = st_setsrid(st_makepoint($4, $5), 4326)::geography, h3_r7 = $6, place_name = $7, starts_at = $8, ends_at = $9,
		details = $10, visibility = $11::public.meet_visibility, team_id = $12,
		recurrence = $13::text,
		series_id = coalesce(series_id, case when $13::text is null then null else gen_random_uuid() end),
		time_zone = coalesce($14, time_zone), dest_lat = $15, dest_lng = $16, dest_name = $17, road_id = $18::uuid,
		capacity = $19
		where id = $1 returning `+meetCols, old.ID, b.Title, b.Kind, b.Lng, b.Lat, h3, b.PlaceName, b.StartsAt, b.EndsAt,
		b.Details, b.Visibility, b.TeamID, b.Recurrence, b.TimeZone, dLat, dLng, dName, b.RoadID, b.Capacity))
	if err != nil {
		Error(w, http.StatusInternalServerError, "could not save meet")
		return
	}
	if m.Visibility == "public" {
		s.publishMeet(m, wire.MapEvent_UPSERT)
	} else if old.Visibility == "public" {
		s.publishMeet(old, wire.MapEvent_REMOVE)
	}
	if !m.StartsAt.Equal(old.StartsAt) {
		go s.push.MeetChanged(context.WithoutCancel(ctx), m.ID, m.Title, "New time: "+m.StartsAt.In(zone(b.TimeZone)).Format("Mon 3:04 PM"))
	}
	JSON(w, http.StatusOK, m)
}

// cancelMeet cancels one occurrence. With scope "following" (body {"scope"} or ?scope=) it
// also cancels every later occurrence of the series and ends the series.
func (s *Service) cancelMeet(w http.ResponseWriter, r *http.Request, c auth.Claims) {
	if !auth.IsUUID(r.PathValue("id")) {
		Error(w, http.StatusNotFound, "not found")
		return
	}
	var b struct {
		Scope string `json:"scope"`
	}
	// The body is optional, but a malformed one must not silently cancel the meet.
	if r.ContentLength != 0 {
		if err := Decode(r, &b); err != nil {
			Error(w, http.StatusBadRequest, "bad body")
			return
		}
	}
	following := b.Scope == "following" || r.URL.Query().Get("scope") == "following"
	if !meetWriteLimit.Allow(c.UserID) {
		Error(w, http.StatusTooManyRequests, "rate limited")
		return
	}
	pool, m, ok := s.hostMeet(w, r, c)
	if !ok {
		return
	}
	// The last column is true for occurrences this statement cancelled; ones cancelled
	// earlier keep their time and their RSVPs were told then.
	q := `update public.meets set cancelled_at = coalesce(cancelled_at, now())
		where id = $1 returning ` + meetCols + `, cancelled_at = now()`
	args := []any{m.ID}
	if following && m.SeriesID != nil {
		q = `update public.meets set cancelled_at = coalesce(cancelled_at, now()), recurrence = null
			where series_id = $1 and starts_at >= $2 returning ` + meetCols + `, cancelled_at = now()`
		args = []any{*m.SeriesID, m.StartsAt}
	}
	ctx := r.Context()
	rows, err := pool.Query(ctx, q, args...)
	if err != nil {
		Error(w, http.StatusInternalServerError, "could not cancel")
		return
	}
	type cancelled struct {
		m     meetJSON
		fresh bool
	}
	var done []cancelled
	for rows.Next() {
		var x cancelled
		if x.m, err = scanMeetWith(rows, &x.fresh); err != nil {
			break
		}
		done = append(done, x)
	}
	rows.Close()
	if err != nil || rows.Err() != nil {
		Error(w, http.StatusInternalServerError, "could not cancel")
		return
	}
	for _, x := range done {
		s.publishMeet(x.m, wire.MapEvent_REMOVE)
		if x.fresh {
			go s.push.MeetChanged(context.WithoutCancel(ctx), x.m.ID, x.m.Title, "Cancelled by the host.")
		}
	}
	w.WriteHeader(http.StatusNoContent)
}
