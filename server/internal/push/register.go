// Package push sends APNs notifications directly over HTTP/2 with a
// token-based (ES256) provider key, and serves POST /internal/notify for the
// Postgres pg_net triggers (DMs, mentions, friend requests). Section 6.
//
// Every notification also becomes a row in public.notifications, the Activity list (NTF-6).
// Only events about you are sent; there are no marketing pushes (NTF-7).
//
// Without APNs configuration it still records the Activity rows but sends
// nothing; that is logged once at startup, not per notification.
package push

import (
	"bytes"
	"context"
	"crypto/ecdsa"
	"crypto/subtle"
	"crypto/x509"
	"encoding/json"
	"encoding/pem"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"os"
	"sync"
	"time"

	"github.com/golang-jwt/jwt/v5"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/pgxpool"

	"waypoints/server/internal/app"
	"waypoints/server/internal/geo"
	"waypoints/server/internal/metrics"
	"waypoints/server/internal/store"
)

// Kind names a notification preference (S3).
type Kind string

const (
	MeetsNearby    Kind = "meets_nearby"
	FriendRequests Kind = "friend_requests"
	Messages       Kind = "messages"
	Mentions       Kind = "mentions"
	ConvoyInvites  Kind = "convoy_invites"
	MeetReminders  Kind = "meet_reminders"
)

// Note is one notification.
type Note struct {
	Kind  Kind
	Title string
	Body  string
	URL   string // waypoints:// deep link

	// Activity row (NTF-6). ActorID is the person who caused it, if any. Dedupe makes the
	// event notify each recipient at most once (NTF-7). Recorded means the database trigger
	// already wrote the rows, so Send only pushes.
	ActorID  string
	Dedupe   string
	Recorded bool
}

// activityKind is the notifications.kind for a push kind.
func activityKind(k Kind) string {
	switch k {
	case MeetsNearby:
		return "meet_nearby"
	case FriendRequests:
		return "friend_request"
	case Messages:
		return "dm"
	case Mentions:
		return "mention"
	case ConvoyInvites:
		return "convoy_invite"
	case MeetReminders:
		return "meet_changed"
	}
	return string(k)
}

// meetsNearbyPerDay caps meets-nearby alerts per person per rolling day (NTF-7).
const meetsNearbyPerDay = 3

// Service sends notifications.
type Service struct {
	store  *store.Store
	log    *slog.Logger
	cfg    app.Config
	key    *ecdsa.PrivateKey
	client *http.Client
	sent   *metrics.Counter
	failed *metrics.Counter

	mu     sync.Mutex
	token  string
	issued time.Time
}

// Register provides *Service and mounts /internal/notify.
func Register(a *app.App) {
	s := &Service{
		store:  app.MustLookup[*store.Store](a),
		log:    a.Log.With("pkg", "push"),
		cfg:    a.Config,
		client: &http.Client{Timeout: 10 * time.Second},
		sent:   a.Metrics.Counter("push_sent_total", "APNs notifications accepted.", nil),
		failed: a.Metrics.Counter("push_failed_total", "APNs notifications rejected or not sent.", nil),
	}
	c := a.Config
	switch {
	case c.APNsKeyPath == "" || c.APNsKeyID == "" || c.APNsTeamID == "" || c.APNsTopic == "":
		s.log.Warn("apns not configured (APNS_KEY_PATH, APNS_KEY_ID, APNS_TEAM_ID, APNS_TOPIC); notifications are recorded only")
	default:
		k, err := loadKey(c.APNsKeyPath)
		if err != nil {
			s.log.Warn("apns key unusable; notifications are recorded only", "err", err)
		}
		s.key = k
	}
	a.Mux.HandleFunc("POST /internal/notify", s.handleNotify)
	app.Provide(a, s)
}

func loadKey(path string) (*ecdsa.PrivateKey, error) {
	raw, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	block, _ := pem.Decode(raw)
	if block == nil {
		return nil, fmt.Errorf("no PEM block")
	}
	k, err := x509.ParsePKCS8PrivateKey(block.Bytes)
	if err != nil {
		return nil, err
	}
	ec, ok := k.(*ecdsa.PrivateKey)
	if !ok {
		return nil, fmt.Errorf("not an EC key")
	}
	return ec, nil
}

func (s *Service) providerToken() (string, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.token != "" && time.Since(s.issued) < 50*time.Minute {
		return s.token, nil
	}
	t := jwt.NewWithClaims(jwt.SigningMethodES256, jwt.MapClaims{"iss": s.cfg.APNsTeamID, "iat": time.Now().Unix()})
	t.Header["kid"] = s.cfg.APNsKeyID
	signed, err := t.SignedString(s.key)
	if err != nil {
		return "", err
	}
	s.token, s.issued = signed, time.Now()
	return signed, nil
}

// Send records an activity row for every recipient (unless n.Recorded) and delivers n to
// every device of every newly recorded user who has n.Kind turned on.
// A recipient who muted the actor, or the thread, channel or team behind n.URL, gets no push
// (SAFE-12, public.is_muted).
func (s *Service) Send(ctx context.Context, userIDs []string, n Note) {
	if len(userIDs) == 0 {
		return
	}
	pool := s.store.Pool()
	if pool == nil {
		s.log.Info("push (no database)", "kind", n.Kind, "users", len(userIDs), "title", n.Title)
		return
	}
	if !n.Recorded {
		userIDs = s.record(ctx, pool, userIDs, n)
		if len(userIDs) == 0 {
			return
		}
	}
	if s.key == nil {
		return // APNs unconfigured; logged once at startup.
	}
	rows, err := pool.Query(ctx, `select d.apns_token, d.environment::text from public.device_tokens d
		left join public.notification_prefs p on p.user_id = d.user_id
		where d.user_id = any($1::uuid[])
		  and coalesce((to_jsonb(p) ->> $2)::boolean, true)
		  and not public.is_muted(d.user_id, nullif($3, '')::uuid, $4)`, userIDs, string(n.Kind), n.ActorID, n.URL)
	if err != nil {
		s.log.Warn("push query", "err", err)
		return
	}
	type dev struct{ token, env string }
	var devs []dev
	for rows.Next() {
		var d dev
		if rows.Scan(&d.token, &d.env) == nil {
			devs = append(devs, d)
		}
	}
	rows.Close()
	if err := rows.Err(); err != nil {
		s.log.Warn("rows iteration", "err", err)
	}
	for _, d := range devs {
		s.deliver(ctx, d.token, d.env, n)
	}
}

// record writes one notifications row per recipient and returns the recipients it wrote,
// dropping the actor, blocked pairs, and repeats of the same event. On a database error it
// returns nobody: pushing anyway would reach blocked users and repeat deduped events.
func (s *Service) record(ctx context.Context, pool *pgxpool.Pool, userIDs []string, n Note) []string {
	rows, err := pool.Query(ctx, `select u::text from unnest($1::uuid[]) u
		where public.record_notification(u, $2, nullif($3, '')::uuid, nullif($4, ''), $5, nullif($6, ''), nullif($7, ''))`,
		userIDs, activityKind(n.Kind), n.ActorID, n.URL, n.Title, n.Body, n.Dedupe)
	if err != nil {
		s.log.Warn("activity insert", "err", err)
		return nil
	}
	out, err := pgx.CollectRows(rows, pgx.RowTo[string])
	if err != nil {
		s.log.Warn("activity insert", "err", err)
		return nil
	}
	return out
}

// payload is the APNs request body: the alert plus the deep link and kind the app routes on.
func payload(n Note) []byte {
	b, _ := json.Marshal(map[string]any{
		"aps":  map[string]any{"alert": map[string]string{"title": n.Title, "body": n.Body}, "sound": "default"},
		"url":  n.URL,
		"kind": n.Kind,
	})
	return b
}

func (s *Service) deliver(ctx context.Context, token, env string, n Note) {
	jwtTok, err := s.providerToken()
	if err != nil {
		s.log.Warn("apns provider token", "err", err)
		s.failed.Inc()
		return
	}
	host := "https://api.push.apple.com"
	if env == "sandbox" {
		host = "https://api.sandbox.push.apple.com"
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, host+"/3/device/"+token, bytes.NewReader(payload(n)))
	if err != nil { // a stored token that does not form a URL
		s.failed.Inc()
		return
	}
	req.Header.Set("authorization", "bearer "+jwtTok)
	req.Header.Set("apns-topic", s.cfg.APNsTopic)
	req.Header.Set("apns-push-type", "alert")
	resp, err := s.client.Do(req)
	if err != nil {
		s.log.Warn("apns send", "err", err)
		s.failed.Inc()
		return
	}
	var body struct {
		Reason string `json:"reason"`
	}
	_ = json.NewDecoder(io.LimitReader(resp.Body, 4<<10)).Decode(&body)
	resp.Body.Close()
	if resp.StatusCode == http.StatusOK {
		s.sent.Inc()
		return
	}
	s.failed.Inc()
	s.log.Warn("apns rejected", "status", resp.StatusCode, "reason", body.Reason)
	// Dead tokens only: Unregistered (410) or BadDeviceToken (400). Other 400s —
	// BadTopic, MessageTooLarge, PayloadEmpty — are our bug, not the device's, and
	// deleting the token on them would wipe a valid registration.
	dead := resp.StatusCode == http.StatusGone ||
		(resp.StatusCode == http.StatusBadRequest && (body.Reason == "BadDeviceToken" || body.Reason == "DeviceTokenNotForTopic"))
	if dead {
		if pool := s.store.Pool(); pool != nil {
			if _, err := pool.Exec(ctx, `delete from public.device_tokens where apns_token = $1`, token); err != nil {
				s.log.Warn("device token delete", "err", err)
			}
		}
	}
}

// MeetNearby notifies users whose presence cell lies within their own radius
// of a new public meet.
func (s *Service) MeetNearby(ctx context.Context, hostID, meetID, title string, latE7, lngE7 int32) {
	pool := s.store.Pool()
	if pool == nil {
		return
	}
	rows, err := pool.Query(ctx, `select p.user_id::text, p.h3_r7, s.notify_radius_km from public.user_presence_cell p
		join public.privacy_settings s on s.user_id = p.user_id
		where s.notify_meets_nearby and p.user_id <> $1
		  and not exists (select 1 from public.blocks b where (b.blocker_id = p.user_id and b.blocked_id = $1)
		                                              or (b.blocker_id = $1 and b.blocked_id = p.user_id))`, hostID)
	if err != nil {
		s.log.Warn("meets nearby query", "err", err)
		return
	}
	var ids []string
	for rows.Next() {
		var id string
		var cell int64
		var km int
		if rows.Scan(&id, &cell, &km) != nil {
			continue
		}
		clat, clng := geo.Centre(uint64(cell))
		if geo.DistanceM(clat, clng, latE7, lngE7) <= float64(km)*1000 {
			ids = append(ids, id)
		}
	}
	rows.Close()
	if err := rows.Err(); err != nil {
		s.log.Warn("rows iteration", "err", err)
	}
	ids = s.underDailyCap(ctx, pool, ids)
	s.Send(ctx, ids, Note{Kind: MeetsNearby, Title: "Meet nearby", Body: title, URL: "waypoints://meet/" + meetID,
		ActorID: hostID, Dedupe: "meet_nearby:" + meetID})
}

// underDailyCap drops users who already had meetsNearbyPerDay meets-nearby alerts in the
// last 24 hours (NTF-7). The notifications table is the count, since Send records first.
// A failed count sends nothing rather than risk exceeding the cap.
func (s *Service) underDailyCap(ctx context.Context, pool *pgxpool.Pool, ids []string) []string {
	if len(ids) == 0 {
		return nil
	}
	rows, err := pool.Query(ctx, `select user_id::text from public.notifications
		where user_id = any($1::uuid[]) and kind = 'meet_nearby' and created_at > now() - interval '24 hours'
		group by user_id having count(*) >= $2`, ids, meetsNearbyPerDay)
	if err != nil {
		s.log.Warn("meets nearby cap", "err", err)
		return nil
	}
	capped := map[string]bool{}
	for rows.Next() {
		var id string
		if rows.Scan(&id) == nil {
			capped[id] = true
		}
	}
	rows.Close()
	if err := rows.Err(); err != nil {
		s.log.Warn("rows iteration", "err", err)
	}
	out := ids[:0:0]
	for _, id := range ids {
		if !capped[id] {
			out = append(out, id)
		}
	}
	return out
}

// MeetChanged notifies everyone who RSVP'd.
func (s *Service) MeetChanged(ctx context.Context, meetID, title, body string) {
	pool := s.store.Pool()
	if pool == nil {
		return
	}
	rows, err := pool.Query(ctx, `select user_id::text from public.meet_rsvps where meet_id = $1`, meetID)
	if err != nil {
		s.log.Warn("meet rsvps query", "err", err)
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
	s.Send(ctx, ids, Note{Kind: MeetReminders, Title: title, Body: body, URL: "waypoints://meet/" + meetID})
}

type notifyBody struct {
	Kind        string   `json:"kind"` // dm, mention, friend_request, convoy_invite
	RecipientID string   `json:"recipient_id"`
	Recipients  []string `json:"recipients"`
	ActorID     string   `json:"actor_id"`
	RefID       string   `json:"ref_id"`
	Preview     string   `json:"preview"`
}

func (s *Service) handleNotify(w http.ResponseWriter, r *http.Request) {
	secret := s.cfg.InternalSecret
	got := r.Header.Get("X-Waypoints-Secret")
	if secret == "" || subtle.ConstantTimeCompare([]byte(secret), []byte(got)) != 1 {
		http.Error(w, "forbidden", http.StatusForbidden)
		return
	}
	var b notifyBody
	if json.NewDecoder(http.MaxBytesReader(w, r.Body, 16<<10)).Decode(&b) != nil {
		http.Error(w, "bad body", http.StatusBadRequest)
		return
	}
	ids := b.Recipients
	if b.RecipientID != "" {
		ids = append(ids, b.RecipientID)
	}
	name := "Someone"
	if b.ActorID != "" {
		if p, err := s.store.Profile(r.Context(), b.ActorID); err == nil && p.DisplayName != "" {
			name = p.DisplayName
		}
	}
	n, ok := noteFor(b, name)
	if !ok {
		http.Error(w, "kind", http.StatusBadRequest)
		return
	}
	n.ActorID = b.ActorID
	n.Recorded = true // the trigger wrote the activity rows (migration W7-2)
	go s.Send(context.WithoutCancel(r.Context()), ids, n)
	w.WriteHeader(http.StatusAccepted)
}

// noteFor is the notification for a trigger event; name is the actor's display name.
func noteFor(b notifyBody, name string) (Note, bool) {
	switch b.Kind {
	case "dm":
		return Note{Kind: Messages, Title: name, Body: b.Preview, URL: "waypoints://thread/" + b.RefID}, true
	case "mention":
		return Note{Kind: Mentions, Title: name + " mentioned you", Body: b.Preview, URL: "waypoints://channel/" + b.RefID}, true
	case "friend_request":
		return Note{Kind: FriendRequests, Title: "Friend request", Body: name + " wants to be friends.", URL: "waypoints://profile/" + b.ActorID}, true
	case "convoy_invite":
		return Note{Kind: ConvoyInvites, Title: "Convoy invite", Body: name + " invited you to a convoy.", URL: "waypoints://convoy/" + b.RefID}, true
	}
	return Note{}, false
}
