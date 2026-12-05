// Package voice mints LiveKit access tokens (POST /v1/voice/token) for team
// voice channels (room ch_<channel_id>) and convoys (room cv_<convoy_id>,
// CNV-11), and closes convoy rooms through LiveKit's RoomService when a
// member leaves or the convoy ends. The LiveKit secret never leaves the gateway.
package voice

import (
	"bytes"
	"context"
	"encoding/json"
	"log/slog"
	"net/http"
	"strconv"
	"strings"
	"time"

	"github.com/golang-jwt/jwt/v5"
	"github.com/jackc/pgx/v5/pgxpool"

	"waypoints/server/internal/api"
	"waypoints/server/internal/app"
	"waypoints/server/internal/auth"
	"waypoints/server/internal/convoy"
	"waypoints/server/internal/store"
)

type service struct {
	cfg     app.Config
	store   *store.Store
	convoys *convoy.Service
	log     *slog.Logger
	http    *http.Client
	tokLim  *api.Limiter
	occLim  *api.Limiter
}

// Register mounts the token endpoint and installs the convoy room closer.
func Register(a *app.App) { register(a) }

func register(a *app.App) *service {
	s := &service{cfg: a.Config, store: app.MustLookup[*store.Store](a), convoys: app.MustLookup[*convoy.Service](a),
		log: a.Log.With("pkg", "voice"), http: &http.Client{Timeout: 5 * time.Second},
		tokLim: api.NewLimiter(30, time.Hour), occLim: api.NewLimiter(30, time.Minute)}
	s.convoys.SetVoice(s)
	v := app.MustLookup[*auth.Verifier](a)
	a.Mux.HandleFunc("POST /v1/voice/token", api.Authed(v, s.token))
	a.Mux.HandleFunc("GET /v1/voice/occupants", api.Authed(v, s.occupants))
	return s
}

func (s *service) configured() bool {
	return s.cfg.LiveKitURL != "" && s.cfg.LiveKitAPIKey != "" && s.cfg.LiveKitAPISecret != ""
}

func (s *service) token(w http.ResponseWriter, r *http.Request, cl auth.Claims) {
	if !s.configured() {
		api.Error(w, http.StatusServiceUnavailable, "voice unavailable")
		return
	}
	var b struct {
		ChannelID string `json:"channel_id"`
		ConvoyID  string `json:"convoy_id"`
	}
	if api.Decode(r, &b) != nil || (b.ChannelID == "") == (b.ConvoyID == "") ||
		(b.ChannelID != "" && !auth.IsUUID(b.ChannelID)) || len(b.ConvoyID) > 64 {
		api.Error(w, http.StatusBadRequest, "bad body")
		return
	}
	if !s.tokLim.Allow(cl.UserID) {
		api.Error(w, http.StatusTooManyRequests, "rate limited")
		return
	}
	p, perr := s.store.Profile(r.Context(), cl.UserID)
	name := cl.UserID
	if perr == nil && p.DisplayName != "" {
		name = p.DisplayName
	}
	var room, identity string
	if b.ConvoyID != "" {
		// Convoy rooms: current members only, identified by realtime uid so a
		// leaving member can be removed by uid (ConvoyLeft).
		if perr != nil || !s.convoys.IsMember(b.ConvoyID, p.UID) {
			api.Error(w, http.StatusForbidden, "not a member")
			return
		}
		room, identity = "cv_"+b.ConvoyID, strconv.FormatUint(p.UID, 10)
	} else {
		pool := api.Pool(w, s.store)
		if pool == nil {
			return
		}
		member, err := inVoiceChannel(r.Context(), pool, b.ChannelID, cl.UserID)
		if err != nil {
			api.Error(w, http.StatusInternalServerError, "database error")
			return
		}
		if !member {
			api.Error(w, http.StatusForbidden, "not a member")
			return
		}
		room, identity = "ch_"+b.ChannelID, cl.UserID
	}
	signed, err := s.sign(identity, name, 6*time.Hour, map[string]any{
		"room": room, "roomJoin": true, "canPublish": true, "canSubscribe": true,
	})
	if err != nil {
		api.Error(w, http.StatusInternalServerError, "token")
		return
	}
	api.JSON(w, http.StatusOK, map[string]string{"url": s.cfg.LiveKitURL, "token": signed})
}

// inVoiceChannel reports whether userID is on the team that owns voice channel channelID.
func inVoiceChannel(ctx context.Context, pool *pgxpool.Pool, channelID, userID string) (bool, error) {
	var member bool
	err := pool.QueryRow(ctx, `select exists (select 1 from public.channels c
		join public.team_members m on m.team_id = c.team_id
		where c.id = $1 and c.kind = 'voice' and m.user_id = $2)`, channelID, userID).Scan(&member)
	return member, err
}

func (s *service) sign(identity, name string, ttl time.Duration, video map[string]any) (string, error) {
	now := time.Now()
	claims := jwt.MapClaims{
		"iss":   s.cfg.LiveKitAPIKey,
		"sub":   identity,
		"nbf":   now.Unix(),
		"exp":   now.Add(ttl).Unix(),
		"video": video,
	}
	if name != "" {
		claims["name"] = name
	}
	return jwt.NewWithClaims(jwt.SigningMethodHS256, claims).SignedString([]byte(s.cfg.LiveKitAPISecret))
}

// ConvoyLeft implements convoy.VoiceRooms: the member drops out of the room.
func (s *service) ConvoyLeft(convoyID string, uid uint64) {
	room := "cv_" + convoyID
	s.roomService("RemoveParticipant", room, map[string]any{"room": room, "identity": strconv.FormatUint(uid, 10)})
}

// ConvoyEnded implements convoy.VoiceRooms: the room closes with the convoy.
func (s *service) ConvoyEnded(convoyID string) {
	room := "cv_" + convoyID
	s.roomService("DeleteRoom", room, map[string]any{"room": room})
}

type occupant struct {
	UserID string `json:"user_id"`
	Name   string `json:"name"`
}

// occupants answers GET /v1/voice/occupants?channel_ids=a,b (TEAM-4): who is
// in each team voice room the caller is a member of. Channels the caller
// cannot join are omitted; an empty object when LiveKit is not configured.
func (s *service) occupants(w http.ResponseWriter, r *http.Request, cl auth.Claims) {
	out := map[string][]occupant{}
	if !s.occLim.Allow(cl.UserID) {
		api.Error(w, http.StatusTooManyRequests, "rate limited")
		return
	}
	if !s.configured() {
		api.JSON(w, http.StatusOK, out)
		return
	}
	var ids []string
	for _, id := range strings.Split(r.URL.Query().Get("channel_ids"), ",") {
		if id = strings.TrimSpace(id); auth.IsUUID(id) {
			ids = append(ids, id)
		}
	}
	if len(ids) > 50 {
		ids = ids[:50]
	}
	if len(ids) == 0 {
		api.JSON(w, http.StatusOK, out)
		return
	}
	pool := api.Pool(w, s.store)
	if pool == nil {
		return
	}
	for _, id := range ids {
		member, err := inVoiceChannel(r.Context(), pool, id, cl.UserID)
		if err != nil {
			s.log.Warn("voice channel membership", "err", err)
			continue
		}
		if !member {
			continue
		}
		list, err := s.listParticipants(r.Context(), "ch_"+id)
		if err != nil {
			s.log.Debug("livekit list participants", "room", "ch_"+id, "err", err)
			continue
		}
		out[id] = list
	}
	api.JSON(w, http.StatusOK, out)
}

// listParticipants calls RoomService.ListParticipants. A room nobody is in
// does not exist; LiveKit answers that with an error, read as empty.
func (s *service) listParticipants(ctx context.Context, room string) ([]occupant, error) {
	tok, err := s.sign("waypoints-gateway", "", time.Minute, map[string]any{"room": room, "roomAdmin": true})
	if err != nil {
		return nil, err
	}
	raw, _ := json.Marshal(map[string]any{"room": room})
	ctx, cancel := context.WithTimeout(ctx, 5*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, s.twirpURL("ListParticipants"), bytes.NewReader(raw))
	if err != nil {
		return nil, err
	}
	req.Header.Set("Authorization", "Bearer "+tok)
	req.Header.Set("Content-Type", "application/json")
	resp, err := s.http.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if resp.StatusCode/100 != 2 {
		return []occupant{}, nil
	}
	var body struct {
		Participants []struct {
			Identity string `json:"identity"`
			Name     string `json:"name"`
		} `json:"participants"`
	}
	if err := json.NewDecoder(resp.Body).Decode(&body); err != nil {
		return nil, err
	}
	list := make([]occupant, 0, len(body.Participants))
	for _, p := range body.Participants {
		list = append(list, occupant{UserID: p.Identity, Name: p.Name})
	}
	return list, nil
}

func (s *service) twirpURL(method string) string {
	base := s.cfg.LiveKitURL
	base = strings.Replace(base, "wss://", "https://", 1)
	base = strings.Replace(base, "ws://", "http://", 1)
	return strings.TrimRight(base, "/") + "/twirp/livekit.RoomService/" + method
}

// roomService calls LiveKit's Twirp RoomService. Failures are logged only: a
// room nobody is in does not exist, and LiveKit closes empty rooms itself.
func (s *service) roomService(method, room string, body map[string]any) {
	if !s.configured() {
		return
	}
	tok, err := s.sign("waypoints-gateway", "", time.Minute, map[string]any{"room": room, "roomAdmin": true, "roomCreate": true})
	if err != nil {
		return
	}
	raw, _ := json.Marshal(body)
	ctx, cancel := context.WithTimeout(context.Background(), 5*time.Second)
	defer cancel()
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, s.twirpURL(method), bytes.NewReader(raw))
	if err != nil {
		s.log.Warn("livekit room service", "method", method, "err", err)
		return
	}
	req.Header.Set("Authorization", "Bearer "+tok)
	req.Header.Set("Content-Type", "application/json")
	resp, err := s.http.Do(req)
	if err != nil {
		s.log.Debug("livekit room service", "method", method, "room", room, "err", err)
		return
	}
	_ = resp.Body.Close()
}
