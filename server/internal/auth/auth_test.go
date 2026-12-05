package auth

import (
	"context"
	"crypto"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/rsa"
	"encoding/base64"
	"encoding/json"
	"errors"
	"flag"
	"math/big"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/golang-jwt/jwt/v5"

	"waypoints/server/internal/app"
	"waypoints/server/internal/store"
)

const sub = "6f1c1d1e-0000-4000-8000-000000000001"

// newApp registers store (memory, or a pool pointing at a closed port when
// deadDB) and auth.
func newApp(t *testing.T, cfg app.Config, deadDB bool) *app.App {
	t.Helper()
	if deadDB {
		cfg.DatabaseURL = "postgres://u:p@127.0.0.1:1/db?connect_timeout=1"
	}
	cfg.Addr, cfg.MetricsAddr = "127.0.0.1:0", "127.0.0.1:0"
	cfg.ShutdownTimeout = time.Second
	a := app.New(cfg)
	store.Register(a)
	Register(a)
	return a
}

func verifier(t *testing.T, a *app.App) *Verifier { return app.MustLookup[*Verifier](a) }

// jwks is a fake Supabase JWKS endpoint.
type jwks struct {
	srv   *httptest.Server
	mu    sync.Mutex
	keys  []jwk
	code  int
	body  string
	hits  atomic.Int32
	ec    *ecdsa.PrivateKey
	rsa   *rsa.PrivateKey
	ecKid string
}

func b64e(b []byte) string { return base64.RawURLEncoding.EncodeToString(b) }

func ecJWK(kid string, k *ecdsa.PrivateKey) jwk {
	return jwk{Kty: "EC", Kid: kid, Crv: "P-256", X: b64e(k.X.Bytes()), Y: b64e(k.Y.Bytes())}
}

func rsaJWK(kid string, k *rsa.PrivateKey) jwk {
	return jwk{Kty: "RSA", Kid: kid, N: b64e(k.N.Bytes()), E: b64e(big.NewInt(int64(k.E)).Bytes())}
}

func newJWKS(t *testing.T) *jwks {
	t.Helper()
	ec, _ := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	rk, _ := rsa.GenerateKey(rand.Reader, 2048)
	j := &jwks{ec: ec, rsa: rk, ecKid: "ec1", code: http.StatusOK}
	j.keys = []jwk{ecJWK("ec1", ec), rsaJWK("rsa1", rk)}
	j.srv = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		j.hits.Add(1)
		if r.URL.Path != "/auth/v1/.well-known/jwks.json" {
			http.NotFound(w, r)
			return
		}
		j.mu.Lock()
		defer j.mu.Unlock()
		w.WriteHeader(j.code)
		if j.body != "" {
			_, _ = w.Write([]byte(j.body))
			return
		}
		_ = json.NewEncoder(w).Encode(map[string]any{"keys": j.keys})
	}))
	t.Cleanup(j.srv.Close)
	return j
}

func (j *jwks) issuer() string { return j.srv.URL + "/auth/v1" }

func sign(t *testing.T, m jwt.SigningMethod, kid string, key any, c jwt.MapClaims) string {
	t.Helper()
	tok := jwt.NewWithClaims(m, c)
	if kid != "" {
		tok.Header["kid"] = kid
	}
	s, err := tok.SignedString(key)
	if err != nil {
		t.Fatal(err)
	}
	return s
}

func claims(iss string, exp time.Duration) jwt.MapClaims {
	c := jwt.MapClaims{"sub": sub, "exp": time.Now().Add(exp).Unix(), "aud": "authenticated"}
	if iss != "" {
		c["iss"] = iss
	}
	return c
}

func TestVerifyJWKS(t *testing.T) {
	j := newJWKS(t)
	a := newApp(t, app.Config{Env: "prod", SupabaseURL: j.srv.URL + "/"}, false)
	v := verifier(t, a)
	if v.jwksURL != j.srv.URL+"/auth/v1/.well-known/jwks.json" || v.issuer != j.issuer() {
		t.Fatalf("urls: %q %q", v.jwksURL, v.issuer)
	}
	other, _ := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	hsWithRSAPub := sign(t, jwt.SigningMethodHS256, "rsa1", j.rsa.PublicKey.N.Bytes(), claims(j.issuer(), time.Hour))

	for _, tc := range []struct {
		name  string
		token string
		ok    bool
	}{
		{"ES256", sign(t, jwt.SigningMethodES256, "ec1", j.ec, claims(j.issuer(), time.Hour)), true},
		{"RS256", sign(t, jwt.SigningMethodRS256, "rsa1", j.rsa, claims(j.issuer(), time.Hour)), true},
		{"expired within leeway", sign(t, jwt.SigningMethodES256, "ec1", j.ec, claims(j.issuer(), -10*time.Second)), true},
		{"empty", "", false},
		{"garbage", "not.a.jwt", false},
		{"expired", sign(t, jwt.SigningMethodES256, "ec1", j.ec, claims(j.issuer(), -time.Minute)), false},
		{"not yet valid", sign(t, jwt.SigningMethodES256, "ec1", j.ec, jwt.MapClaims{"sub": sub, "iss": j.issuer(),
			"exp": time.Now().Add(time.Hour).Unix(), "nbf": time.Now().Add(time.Hour).Unix()}), false},
		{"no exp", sign(t, jwt.SigningMethodES256, "ec1", j.ec, jwt.MapClaims{"sub": sub, "iss": j.issuer()}), false},
		{"no sub", sign(t, jwt.SigningMethodES256, "ec1", j.ec, jwt.MapClaims{"iss": j.issuer(), "exp": time.Now().Add(time.Hour).Unix()}), false},
		{"empty sub", sign(t, jwt.SigningMethodES256, "ec1", j.ec, jwt.MapClaims{"sub": "", "iss": j.issuer(), "exp": time.Now().Add(time.Hour).Unix()}), false},
		{"wrong issuer", sign(t, jwt.SigningMethodES256, "ec1", j.ec, claims("https://evil.example/auth/v1", time.Hour)), false},
		{"no issuer", sign(t, jwt.SigningMethodES256, "ec1", j.ec, claims("", time.Hour)), false},
		{"wrong key for kid", sign(t, jwt.SigningMethodES256, "ec1", other, claims(j.issuer(), time.Hour)), false},
		{"ES256 under RSA kid", sign(t, jwt.SigningMethodES256, "rsa1", j.ec, claims(j.issuer(), time.Hour)), false},
		{"unknown kid", sign(t, jwt.SigningMethodES256, "nope", j.ec, claims(j.issuer(), time.Hour)), false},
		{"ES384 not allowed", sign(t, jwt.SigningMethodES384, "ec1", mustP384(t), claims(j.issuer(), time.Hour)), false},
		{"HS512 not allowed", sign(t, jwt.SigningMethodHS512, "", []byte("s"), claims(j.issuer(), time.Hour)), false},
		{"alg none", sign(t, jwt.SigningMethodNone, "ec1", jwt.UnsafeAllowNoneSignatureType, claims(j.issuer(), time.Hour)), false},
		{"HS256 with no secret configured (alg confusion)", hsWithRSAPub, false},
	} {
		c, err := v.Verify(context.Background(), tc.token)
		if tc.ok {
			if err != nil || c.UserID != sub || c.Expiry.IsZero() {
				t.Errorf("%s: got %+v, %v; want accepted", tc.name, c, err)
			}
		} else if !errors.Is(err, ErrUnauthorized) || c != (Claims{}) {
			t.Errorf("%s: got %+v, %v; want ErrUnauthorized", tc.name, c, err)
		}
	}
}

func mustP384(t *testing.T) *ecdsa.PrivateKey {
	k, err := ecdsa.GenerateKey(elliptic.P384(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	return k
}

func TestKeyRotationAndRefetchThrottle(t *testing.T) {
	j := newJWKS(t)
	a := newApp(t, app.Config{Env: "prod", SupabaseURL: j.srv.URL}, false)
	v := verifier(t, a)
	ctx := context.Background()

	ok := sign(t, jwt.SigningMethodES256, "ec1", j.ec, claims(j.issuer(), time.Hour))
	if _, err := v.Verify(ctx, ok); err != nil {
		t.Fatal(err)
	}
	if n := j.hits.Load(); n != 1 {
		t.Fatalf("first unknown kid fetched %d times, want 1", n)
	}
	// Known kid: served from cache.
	if _, err := v.Verify(ctx, ok); err != nil || j.hits.Load() != 1 {
		t.Fatalf("cached key refetched: hits=%d err=%v", j.hits.Load(), err)
	}

	// Rotate in a new key: within 30 s of the last fetch it is not fetched,
	// even under a burst of concurrent callers.
	k2, _ := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	j.mu.Lock()
	j.keys = append(j.keys, ecJWK("ec2", k2))
	j.mu.Unlock()
	tok2 := sign(t, jwt.SigningMethodES256, "ec2", k2, claims(j.issuer(), time.Hour))
	if _, err := v.Verify(ctx, tok2); !errors.Is(err, ErrUnauthorized) {
		t.Fatalf("new kid accepted before the throttle window: %v", err)
	}
	if j.hits.Load() != 1 {
		t.Fatalf("throttled refetch happened: hits=%d", j.hits.Load())
	}

	v.mu.Lock()
	v.lastFetch = time.Now().Add(-time.Minute)
	v.mu.Unlock()
	var wg sync.WaitGroup
	var accepted atomic.Int32
	for range 20 {
		wg.Go(func() {
			if _, err := v.Verify(ctx, tok2); err == nil {
				accepted.Add(1)
			}
		})
	}
	wg.Wait()
	if n := j.hits.Load(); n != 2 {
		t.Fatalf("20 concurrent unknown-kid verifies fetched %d times, want exactly 1 more", n-1)
	}
	if accepted.Load() == 0 {
		t.Fatal("rotated key never accepted")
	}
	if _, err := v.Verify(ctx, tok2); err != nil {
		t.Fatalf("rotated key not cached: %v", err)
	}

	// A refetch that still lacks the kid rejects.
	v.mu.Lock()
	v.lastFetch = time.Time{}
	v.mu.Unlock()
	if _, err := v.Verify(ctx, sign(t, jwt.SigningMethodES256, "ghost", k2, claims(j.issuer(), time.Hour))); !errors.Is(err, ErrUnauthorized) {
		t.Fatalf("missing kid after refetch: %v", err)
	}
}

func TestRefreshFailures(t *testing.T) {
	j := newJWKS(t)
	a := newApp(t, app.Config{Env: "prod", SupabaseURL: j.srv.URL}, false)
	v := verifier(t, a)
	ctx := context.Background()
	tok := sign(t, jwt.SigningMethodES256, "ec1", j.ec, claims(j.issuer(), time.Hour))

	for _, tc := range []struct {
		name string
		code int
		body string
	}{
		{"http 500", http.StatusInternalServerError, ""},
		{"bad json", http.StatusOK, "{"},
	} {
		j.mu.Lock()
		j.code, j.body = tc.code, tc.body
		j.mu.Unlock()
		v.mu.Lock()
		v.lastFetch = time.Time{}
		v.mu.Unlock()
		if err := v.refresh(ctx); err == nil {
			t.Errorf("%s: refresh succeeded", tc.name)
		}
		if _, err := v.Verify(ctx, tok); !errors.Is(err, ErrUnauthorized) {
			t.Errorf("%s: verify got %v", tc.name, err)
		}
	}
	j.srv.Close()
	if err := v.refresh(ctx); err == nil {
		t.Error("refresh against a closed server succeeded")
	}
	v.jwksURL = "http://bad host/"
	if err := v.refresh(ctx); err == nil {
		t.Error("refresh with an invalid URL succeeded")
	}
	// A failed refresh keeps the previous keys.
	v.keys = map[string]crypto.PublicKey{"x": &j.ec.PublicKey}
	_ = v.refresh(ctx)
	if _, ok := v.keys["x"]; !ok {
		t.Error("failed refresh wiped the key set")
	}
}

func TestJWKPublic(t *testing.T) {
	ec, _ := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	rk, _ := rsa.GenerateKey(rand.Reader, 2048)
	good := ecJWK("k", ec)
	// A coordinate with a leading zero byte is shorter than 32 bytes; it must
	// be left-padded, not rejected.
	var short *ecdsa.PrivateKey
	for short == nil {
		k, _ := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
		if len(k.X.Bytes()) < 32 || len(k.Y.Bytes()) < 32 {
			short = k
		}
	}
	for _, tc := range []struct {
		name string
		k    jwk
		ok   bool
	}{
		{"EC", good, true},
		{"EC short coordinate", ecJWK("s", short), true},
		{"RSA", rsaJWK("r", rk), true},
		{"EC P-384", jwk{Kty: "EC", Crv: "P-384", X: good.X, Y: good.Y}, false},
		{"EC bad x", jwk{Kty: "EC", Crv: "P-256", X: "!!", Y: good.Y}, false},
		{"EC bad y", jwk{Kty: "EC", Crv: "P-256", X: good.X, Y: "!!"}, false},
		{"EC x too long", jwk{Kty: "EC", Crv: "P-256", X: b64e(make([]byte, 33)), Y: good.Y}, false},
		{"EC point not on curve", jwk{Kty: "EC", Crv: "P-256", X: b64e([]byte{1}), Y: b64e([]byte{1})}, false},
		{"RSA bad n", jwk{Kty: "RSA", N: "!!", E: "AQAB"}, false},
		{"RSA bad e", jwk{Kty: "RSA", N: b64e(rk.N.Bytes()), E: "!!"}, false},
		{"oct", jwk{Kty: "oct"}, false},
		{"empty", jwk{}, false},
	} {
		pk, err := tc.k.public()
		if (err == nil) != tc.ok {
			t.Errorf("%s: err=%v", tc.name, err)
		}
		if tc.name == "EC short coordinate" && err == nil && !pk.(*ecdsa.PublicKey).Equal(&short.PublicKey) {
			t.Error("short coordinate decoded to the wrong key")
		}
		if tc.name == "RSA" && err == nil && !pk.(*rsa.PublicKey).Equal(&rk.PublicKey) {
			t.Error("RSA decoded to the wrong key")
		}
	}
}

func TestHS256DevSecret(t *testing.T) {
	t.Setenv("WAYPOINTS_DEV_JWT_SECRET", "dev-secret")
	a := newApp(t, app.Config{Env: "dev"}, false)
	v := verifier(t, a)
	ctx := context.Background()
	for _, tc := range []struct {
		name  string
		token string
		ok    bool
	}{
		{"right secret", sign(t, jwt.SigningMethodHS256, "", []byte("dev-secret"), claims("", time.Hour)), true},
		{"wrong secret", sign(t, jwt.SigningMethodHS256, "", []byte("other"), claims("", time.Hour)), false},
		{"expired", sign(t, jwt.SigningMethodHS256, "", []byte("dev-secret"), claims("", -time.Hour)), false},
		{"no sub", sign(t, jwt.SigningMethodHS256, "", []byte("dev-secret"), jwt.MapClaims{"exp": time.Now().Add(time.Hour).Unix()}), false},
		{"no exp", sign(t, jwt.SigningMethodHS256, "", []byte("dev-secret"), jwt.MapClaims{"sub": sub}), false},
		// No SUPABASE_URL: asymmetric tokens have nothing to verify against.
		{"ES256 without JWKS", sign(t, jwt.SigningMethodES256, "k", mustP256(t), claims("x", time.Hour)), false},
	} {
		_, err := v.Verify(ctx, tc.token)
		if (err == nil) != tc.ok {
			t.Errorf("%s: err=%v", tc.name, err)
		}
	}
}

func mustP256(t *testing.T) *ecdsa.PrivateKey {
	k, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	return k
}

func TestDevSecretIgnoredOutsideDev(t *testing.T) {
	t.Setenv("WAYPOINTS_DEV_JWT_SECRET", "dev-secret")
	for _, env := range []string{"prod", "bench"} {
		v := verifier(t, newApp(t, app.Config{Env: env}, false))
		if len(v.hsSecrets) != 0 {
			t.Fatalf("%s: dev secret honoured", env)
		}
		tok := sign(t, jwt.SigningMethodHS256, "", []byte("dev-secret"), claims("", time.Hour))
		if _, err := v.Verify(context.Background(), tok); !errors.Is(err, ErrUnauthorized) {
			t.Errorf("%s: dev token accepted: %v", env, err)
		}
	}
}

func TestBenchSecret(t *testing.T) {
	if err := flag.Set("bench", "true"); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { _ = flag.Set("bench", "false") })
	if !Bench() {
		t.Fatal("Bench() false with -bench")
	}
	v := verifier(t, newApp(t, app.Config{Env: "bench", BenchSecret: "b"}, false))
	tok := sign(t, jwt.SigningMethodHS256, "", []byte("b"), claims("", time.Hour))
	if _, err := v.Verify(context.Background(), tok); err != nil {
		t.Fatalf("bench token rejected: %v", err)
	}
	for _, tc := range []struct {
		name string
		cfg  app.Config
		want string
	}{
		{"bench outside bench env", app.Config{Env: "dev", BenchSecret: "b"}, "requires WAYPOINTS_ENV=bench"},
		{"bench without secret", app.Config{Env: "bench"}, "requires WAYPOINTS_BENCH_SECRET"},
	} {
		a := newApp(t, tc.cfg, false)
		ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
		err := a.Run(ctx)
		cancel()
		if err == nil || !strings.Contains(err.Error(), tc.want) {
			t.Errorf("%s: Run = %v, want %q", tc.name, err, tc.want)
		}
	}
}

func TestStartupFetchIsNotFatal(t *testing.T) {
	j := newJWKS(t)
	j.code = http.StatusInternalServerError
	a := newApp(t, app.Config{Env: "prod", SupabaseURL: j.srv.URL}, false)
	ctx, cancel := context.WithCancel(context.Background())
	done := make(chan error, 1)
	go func() { done <- a.Run(ctx) }()
	deadline := time.Now().Add(2 * time.Second)
	for j.hits.Load() == 0 && time.Now().Before(deadline) {
		time.Sleep(10 * time.Millisecond)
	}
	cancel()
	if err := <-done; err != nil {
		t.Fatalf("Run failed on a JWKS outage: %v", err)
	}
	if j.hits.Load() == 0 {
		t.Fatal("no startup JWKS fetch")
	}
}

func TestFromRequest(t *testing.T) {
	t.Setenv("WAYPOINTS_DEV_JWT_SECRET", "dev-secret")
	v := verifier(t, newApp(t, app.Config{Env: "dev"}, false))
	tok := sign(t, jwt.SigningMethodHS256, "", []byte("dev-secret"), claims("", time.Hour))
	for _, tc := range []struct {
		header string
		ok     bool
	}{
		{"Bearer " + tok, true},
		{"Bearer  " + tok + " ", true},
		{"", false},
		{tok, false},
		{"Basic " + tok, false},
		{"Bearer ", false},
		{"Bearer", false},
	} {
		r := httptest.NewRequest(http.MethodGet, "/", nil)
		if tc.header != "" {
			r.Header.Set("Authorization", tc.header)
		}
		c, err := v.FromRequest(r)
		if (err == nil) != tc.ok || tc.ok && c.UserID != sub {
			t.Errorf("header %.20q: %+v %v", tc.header, c, err)
		}
	}
}

func TestIsUUID(t *testing.T) {
	for _, tc := range []struct {
		s  string
		ok bool
	}{
		{sub, true},
		{"6F1C1D1E-0000-4000-8000-00000000000A", true},
		{"", false},
		{"6f1c1d1e00004000800000000000000001", false},
		{"6f1c1d1e-0000-4000-8000-00000000000", false},
		{"6f1c1d1e-0000-4000-8000-0000000000001", false},
		{"6f1c1d1e_0000-4000-8000-000000000001", false},
		{"6f1c1d1e-0000-4000-8000-00000000000g", false},
		{"6f1c1d1e-0000-4000-80-0-000000000001", false},
		{"'; drop table x; --------------------", false},
	} {
		if IsUUID(tc.s) != tc.ok {
			t.Errorf("IsUUID(%q) = %v", tc.s, !tc.ok)
		}
	}
}

func TestSuspensionsMemoryMode(t *testing.T) {
	t.Setenv("WAYPOINTS_DEV_JWT_SECRET", "dev-secret")
	v := verifier(t, newApp(t, app.Config{Env: "dev"}, false))
	if v.susp.suspended(context.Background(), sub) {
		t.Error("memory mode suspends")
	}
	if got := v.SuspendedAmong(context.Background(), []string{sub}); got != nil {
		t.Errorf("memory mode SuspendedAmong = %v", got)
	}
}

func TestSuspensionsCacheAndFailOpen(t *testing.T) {
	t.Setenv("WAYPOINTS_DEV_JWT_SECRET", "dev-secret")
	v := verifier(t, newApp(t, app.Config{Env: "dev"}, true)) // pool to a closed port
	ctx := context.Background()
	tok := sign(t, jwt.SigningMethodHS256, "", []byte("dev-secret"), claims("", time.Hour))

	// Database down, nothing cached: fail open.
	if _, err := v.Verify(ctx, tok); err != nil {
		t.Fatalf("db outage locked a user out: %v", err)
	}
	if got := v.SuspendedAmong(ctx, []string{sub}); got != nil {
		t.Errorf("sweep during outage = %v", got)
	}
	if got := v.SuspendedAmong(ctx, []string{"not-a-uuid"}); got != nil {
		t.Errorf("sweep of non-uuids = %v", got)
	}
	// Non-uuid subjects never reach the database.
	if v.susp.suspended(ctx, "dev-user") {
		t.Error("non-uuid suspended")
	}

	// A fresh cached suspension is enforced without the database.
	v.susp.mu.Lock()
	v.susp.cache[sub] = suspensionEntry{suspended: true, checked: time.Now()}
	v.susp.mu.Unlock()
	if _, err := v.Verify(ctx, tok); !errors.Is(err, ErrSuspended) || !errors.Is(err, ErrUnauthorized) {
		t.Fatalf("cached suspension: %v", err)
	}
	// A stale entry is re-read; with the database down the last answer stands.
	v.susp.mu.Lock()
	v.susp.cache[sub] = suspensionEntry{suspended: true, checked: time.Now().Add(-2 * suspensionTTL)}
	v.susp.mu.Unlock()
	if _, err := v.Verify(ctx, tok); !errors.Is(err, ErrSuspended) {
		t.Fatalf("stale suspension during outage: %v", err)
	}
	v.susp.mu.Lock()
	v.susp.cache[sub] = suspensionEntry{suspended: false, checked: time.Now().Add(-2 * suspensionTTL)}
	v.susp.mu.Unlock()
	if _, err := v.Verify(ctx, tok); err != nil {
		t.Fatalf("stale clear entry during outage: %v", err)
	}
}
