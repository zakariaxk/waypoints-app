// Package api serves the gateway's JSON writes that need instant geographic
// fan-out or a push: reports and meets (section 6). Each handler writes
// Postgres, then publishes a MapEvent to every viewer whose viewport holds the
// point.
package api

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"log/slog"
	"net/http"
	"strings"
	"time"

	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"

	"waypoints/server/internal/app"
	"waypoints/server/internal/auth"
	"waypoints/server/internal/geo"
	"waypoints/server/internal/push"
	"waypoints/server/internal/store"
	"waypoints/server/internal/wire"
	"waypoints/server/internal/ws"
)

// Service holds the handlers' dependencies.
type Service struct {
	store *store.Store
	auth  *auth.Verifier
	ws    *ws.Server
	push  *push.Service
	log   *slog.Logger
	apple *appleRevoker // nil until WAYPOINTS_APPLE_* is configured
}

// Register mounts the report and meet endpoints.
func Register(a *app.App) {
	s := &Service{
		store: app.MustLookup[*store.Store](a),
		auth:  app.MustLookup[*auth.Verifier](a),
		ws:    app.MustLookup[*ws.Server](a),
		log:   a.Log,
	}
	s.push = app.MustLookup[*push.Service](a)
	s.apple = loadAppleRevoker(a)
	s.registerApple(a)
	a.Mux.HandleFunc("POST /v1/reports", Authed(s.auth, s.postReport))
	a.Mux.HandleFunc("POST /v1/reports/{id}/vote", Authed(s.auth, s.voteReport))
	a.Mux.HandleFunc("DELETE /v1/reports/{id}", Authed(s.auth, s.undoReport))
	s.registerMeets(a) // meets.go
	app.Provide(a, s)
}

// MARK: shared HTTP helpers, used by convoy and voice too.

// userLimit is the per-user ceiling on authenticated JSON endpoints: 2 req/s
// sustained is far above anything the app does (REST is event-driven; live
// data flows over the socket) and stops a scripted client from turning every
// endpoint into a database write amplifier.
var userLimit = app.NewLimiter(120, time.Minute)

// Handler is an authenticated handler.
type Handler func(w http.ResponseWriter, r *http.Request, c auth.Claims)

// Authed verifies the bearer token before calling h.
func Authed(v *auth.Verifier, h Handler) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		c, err := v.FromRequest(r)
		if errors.Is(err, auth.ErrSuspended) {
			Error(w, http.StatusForbidden, "suspended")
			return
		}
		if err != nil {
			Error(w, http.StatusUnauthorized, "unauthorized")
			return
		}
		if !userLimit.Allow(c.UserID) {
			Error(w, http.StatusTooManyRequests, "rate limited")
			return
		}
		h(w, r, c)
	}
}

// Error writes {"error": msg}.
func Error(w http.ResponseWriter, code int, msg string) {
	JSON(w, code, map[string]string{"error": msg})
}

// JSON writes v with status code.
func JSON(w http.ResponseWriter, code int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(code)
	if v != nil {
		_ = json.NewEncoder(w).Encode(v)
	}
}

// Decode reads a JSON body of at most 64 KB. Unknown fields and trailing
// data are rejected: every client body is a fixed DTO, so anything else is a
// bug or an attempt to smuggle fields past validation.
func Decode(r *http.Request, v any) error {
	dec := json.NewDecoder(http.MaxBytesReader(nil, r.Body, 64<<10))
	dec.DisallowUnknownFields()
	if err := dec.Decode(v); err != nil {
		return err
	}
	var extra json.RawMessage
	if err := dec.Decode(&extra); !errors.Is(err, io.EOF) {
		return errors.New("trailing data")
	}
	return nil
}

// ValidCoord reports whether lat and lng are degrees on the globe. It checks the
// floats before any wire conversion: an out-of-range value would overflow
// int32 in geo.E7 and could wrap back into range.
func ValidCoord(lat, lng float64) bool {
	return lat >= -90 && lat <= 90 && lng >= -180 && lng <= 180
}

// Pool returns the pool or writes 503.
func Pool(w http.ResponseWriter, s *store.Store) *pgxpool.Pool {
	p := s.Pool()
	if p == nil {
		Error(w, http.StatusServiceUnavailable, "database unavailable")
	}
	return p
}

// Limiter is a per-key sliding window (app.Limiter).
type Limiter = app.Limiter

// NewLimiter allows n events per window per key.
func NewLimiter(n int, window time.Duration) *Limiter { return app.NewLimiter(n, window) }

// MARK: reports

// Map report abuse limit (SAFE-9).
const (
	reportLimit  = 10
	reportWindow = "10 minutes"
)

// reportVoteLimit bounds vote and undo writes per user; the Postgres-backed
// report limit only covers creation.
var reportVoteLimit = app.NewLimiter(60, time.Hour)

var lifetimes = map[string]time.Duration{
	"police":     45 * time.Minute,
	"hazard":     2 * time.Hour,
	"closure":    24 * time.Hour,
	"pothole":    90 * 24 * time.Hour,
	"rough_road": 90 * 24 * time.Hour,
}

var permanentKinds = map[string]bool{"speed_bump": true, "steep_entrance": true, "fuel_e85": true,
	"speed_camera": true, "red_light_camera": true}

type reportJSON struct {
	ID            string     `json:"id"`
	AuthorID      string     `json:"author_id"`
	Kind          string     `json:"kind"`
	Lat           float64    `json:"lat"`
	Lng           float64    `json:"lng"`
	Note          *string    `json:"note"`
	Confirmations int        `json:"confirmations"`
	ExpiresAt     *time.Time `json:"expires_at"`
	Permanent     bool       `json:"permanent"`
	CreatedAt     time.Time  `json:"created_at"`
}

const reportCols = `id::text, author_id::text, kind::text, st_y(geom::geometry), st_x(geom::geometry), note,
	confirmations, expires_at, permanent, created_at`

func scanReport(row pgx.Row) (reportJSON, error) {
	var r reportJSON
	err := row.Scan(&r.ID, &r.AuthorID, &r.Kind, &r.Lat, &r.Lng, &r.Note, &r.Confirmations, &r.ExpiresAt, &r.Permanent, &r.CreatedAt)
	return r, err
}

func (s *Service) publishReport(r reportJSON, op wire.MapEvent_Op) {
	s.ws.PublishMapEvent(&wire.MapEvent{Kind: wire.MapEvent_REPORT, Id: r.ID, Op: op,
		LatE7: geo.E7(r.Lat), LngE7: geo.E7(r.Lng), Subtype: r.Kind, Title: strings.ReplaceAll(r.Kind, "_", " ")})
}

func (s *Service) postReport(w http.ResponseWriter, r *http.Request, c auth.Claims) {
	var body struct {
		Kind string  `json:"kind"`
		Lat  float64 `json:"lat"`
		Lng  float64 `json:"lng"`
		Note *string `json:"note"`
	}
	if Decode(r, &body) != nil {
		Error(w, http.StatusBadRequest, "bad body")
		return
	}
	_, temp := lifetimes[body.Kind]
	if !temp && !permanentKinds[body.Kind] {
		Error(w, http.StatusBadRequest, "kind")
		return
	}
	if !ValidCoord(body.Lat, body.Lng) {
		Error(w, http.StatusBadRequest, "location")
		return
	}
	if body.Note != nil && len([]rune(*body.Note)) > 120 {
		Error(w, http.StatusBadRequest, "note")
		return
	}
	pool := Pool(w, s.store)
	if pool == nil {
		return
	}
	ctx := r.Context()
	// SAFE-9: 10 map reports in 10 minutes, counted in Postgres so the limit holds across
	// nodes. A new report and a confirmation each write a "still there" vote by the caller.
	var recent int
	if err := pool.QueryRow(ctx, `select count(*) from public.report_votes
		where user_id = $1::uuid and still_there and created_at > now() - $2::interval`,
		c.UserID, reportWindow).Scan(&recent); err != nil {
		Error(w, http.StatusInternalServerError, "could not save report")
		return
	}
	if recent >= reportLimit {
		Error(w, http.StatusTooManyRequests, "rate limited")
		return
	}
	var expires *time.Time
	if d, ok := lifetimes[body.Kind]; ok {
		t := time.Now().Add(d)
		expires = &t
	}
	h3 := int64(geo.Cell(geo.E7(body.Lat), geo.E7(body.Lng), geo.ResCell))

	// Merge with a live report of the same kind within 30 m: that is a confirmation.
	var existing string
	err := pool.QueryRow(ctx, `select id::text from public.reports
		where kind = $1::public.report_kind and (permanent or expires_at > now())
		  and st_dwithin(geom, st_setsrid(st_makepoint($2, $3), 4326)::geography, 30)
		order by created_at desc limit 1`, body.Kind, body.Lng, body.Lat).Scan(&existing)
	var rep reportJSON
	switch {
	case err == nil:
		rep, err = s.confirm(ctx, pool, existing, c.UserID, body.Kind)
	case errors.Is(err, pgx.ErrNoRows):
		rep, err = scanReport(pool.QueryRow(ctx, `insert into public.reports
			(author_id, kind, geom, h3_r7, note, expires_at, permanent)
			values ($1, $2::public.report_kind, st_setsrid(st_makepoint($3, $4), 4326)::geography, $5, $6, $7, $8)
			returning `+reportCols, c.UserID, body.Kind, body.Lng, body.Lat, h3, body.Note, expires, expires == nil))
		if err == nil {
			_, err = pool.Exec(ctx, `insert into public.report_votes (report_id, user_id, still_there) values ($1, $2, true)
				on conflict do nothing`, rep.ID, c.UserID)
		}
	}
	if err != nil {
		Error(w, http.StatusInternalServerError, "could not save report")
		return
	}
	s.publishReport(rep, wire.MapEvent_UPSERT)
	JSON(w, http.StatusCreated, rep)
}

func (s *Service) confirm(ctx context.Context, pool *pgxpool.Pool, id, userID, kind string) (reportJSON, error) {
	var ext any
	if d, ok := lifetimes[kind]; ok {
		ext = time.Now().Add(d)
	}
	// Only a real vote change counts: repeat "still there" taps must not inflate the
	// number (the DO UPDATE WHERE makes a same-value re-vote return no row).
	var changed bool
	err := pool.QueryRow(ctx, `insert into public.report_votes (report_id, user_id, still_there, created_at)
		values ($1, $2, true, now()) on conflict (report_id, user_id)
		do update set still_there = true, created_at = now() where not report_votes.still_there
		returning true`, id, userID).Scan(&changed)
	if err != nil && !errors.Is(err, pgx.ErrNoRows) {
		return reportJSON{}, err
	}
	return scanReport(pool.QueryRow(ctx, `update public.reports set confirmations = confirmations + $3::boolean::int,
		expires_at = case when permanent then expires_at else greatest(expires_at, $2::timestamptz) end
		where id = $1 returning `+reportCols, id, ext, changed))
}

func (s *Service) voteReport(w http.ResponseWriter, r *http.Request, c auth.Claims) {
	var body struct {
		StillThere bool `json:"still_there"`
	}
	if Decode(r, &body) != nil {
		Error(w, http.StatusBadRequest, "bad body")
		return
	}
	id := r.PathValue("id")
	if !auth.IsUUID(id) {
		Error(w, http.StatusNotFound, "not found")
		return
	}
	if !reportVoteLimit.Allow(c.UserID) {
		Error(w, http.StatusTooManyRequests, "rate limited")
		return
	}
	pool := Pool(w, s.store)
	if pool == nil {
		return
	}
	ctx := r.Context()
	// Only a live report takes votes: a "still there" on an expired one must not revive it.
	rep, err := scanReport(pool.QueryRow(ctx, `select `+reportCols+` from public.reports
		where id = $1 and (permanent or expires_at > now())`, id))
	if errors.Is(err, pgx.ErrNoRows) {
		Error(w, http.StatusNotFound, "not found")
		return
	}
	if err != nil {
		Error(w, http.StatusInternalServerError, "could not vote")
		return
	}
	if body.StillThere {
		rep, err = s.confirm(ctx, pool, id, c.UserID, rep.Kind)
		if err != nil {
			Error(w, http.StatusInternalServerError, "could not vote")
			return
		}
		s.publishReport(rep, wire.MapEvent_UPSERT)
		JSON(w, http.StatusOK, rep)
		return
	}
	_, err = pool.Exec(ctx, `insert into public.report_votes (report_id, user_id, still_there, created_at)
		values ($1, $2, false, now()) on conflict (report_id, user_id) do update set still_there = false, created_at = now()`, id, c.UserID)
	if err != nil {
		Error(w, http.StatusInternalServerError, "could not vote")
		return
	}
	// Two "Gone" votes with no later "Still there" remove the report (section 5.3).
	var gone int
	if err := pool.QueryRow(ctx, `select count(*) from public.report_votes v where v.report_id = $1 and not v.still_there
		and v.created_at > coalesce((select max(created_at) from public.report_votes where report_id = $1 and still_there),
		                            '-infinity'::timestamptz)`, id).Scan(&gone); err != nil {
		// The vote is saved; keep the report rather than guess it gone.
		s.log.Warn("gone vote count", "err", err)
	}
	if gone >= 2 {
		if _, err := pool.Exec(ctx, `delete from public.reports where id = $1`, id); err != nil {
			s.log.Warn("gone report delete", "err", err)
		} else {
			s.publishReport(rep, wire.MapEvent_REMOVE)
		}
	}
	JSON(w, http.StatusOK, rep)
}

// undoReport removes the author's own report within 5 minutes of posting (M5 "Undo").
func (s *Service) undoReport(w http.ResponseWriter, r *http.Request, c auth.Claims) {
	id := r.PathValue("id")
	if !auth.IsUUID(id) {
		Error(w, http.StatusNotFound, "not found")
		return
	}
	if !reportVoteLimit.Allow(c.UserID) {
		Error(w, http.StatusTooManyRequests, "rate limited")
		return
	}
	pool := Pool(w, s.store)
	if pool == nil {
		return
	}
	rep, err := scanReport(pool.QueryRow(r.Context(), `delete from public.reports
		where id = $1 and author_id = $2 and created_at > now() - interval '5 minutes' returning `+reportCols,
		id, c.UserID))
	if errors.Is(err, pgx.ErrNoRows) {
		Error(w, http.StatusNotFound, "not found")
		return
	}
	if err != nil {
		Error(w, http.StatusInternalServerError, "could not undo")
		return
	}
	s.publishReport(rep, wire.MapEvent_REMOVE)
	w.WriteHeader(http.StatusNoContent)
}
