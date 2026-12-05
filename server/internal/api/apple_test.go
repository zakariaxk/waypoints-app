package api

import (
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/rsa"
	"crypto/x509"
	"encoding/pem"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"github.com/golang-jwt/jwt/v5"

	"waypoints/server/internal/app"
)

func ecPEM(t *testing.T) (*ecdsa.PrivateKey, string) {
	t.Helper()
	k, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		t.Fatal(err)
	}
	der, _ := x509.MarshalPKCS8PrivateKey(k)
	return k, string(pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: der}))
}

func setApple(t *testing.T, key string) {
	t.Setenv("WAYPOINTS_APPLE_CLIENT_ID", "app.waypoints.ios")
	t.Setenv("WAYPOINTS_APPLE_TEAM_ID", "TEAM123")
	t.Setenv("WAYPOINTS_APPLE_KEY_ID", "KEY123")
	t.Setenv("WAYPOINTS_APPLE_PRIVATE_KEY", key)
}

func TestLoadAppleRevoker(t *testing.T) {
	a := app.New(app.Config{LogLevel: 12})
	if loadAppleRevoker(a) != nil {
		t.Fatal("unconfigured must be nil")
	}
	k, p := ecPEM(t)

	setApple(t, strings.ReplaceAll(p, "\n", `\n`)) // escaped newlines, as in a .env line
	r := loadAppleRevoker(a)
	if r == nil || !r.key.Equal(k) || r.clientID != "app.waypoints.ios" || r.teamID != "TEAM123" || r.keyID != "KEY123" {
		t.Fatalf("inline key: %+v", r)
	}

	path := filepath.Join(t.TempDir(), "AuthKey.p8")
	if err := os.WriteFile(path, []byte(p), 0o600); err != nil {
		t.Fatal(err)
	}
	setApple(t, path)
	if r := loadAppleRevoker(a); r == nil || !r.key.Equal(k) {
		t.Fatal("key from path")
	}

	rk, _ := rsa.GenerateKey(rand.Reader, 1024)
	der, _ := x509.MarshalPKCS8PrivateKey(rk)
	for name, v := range map[string]string{
		"missing file": filepath.Join(t.TempDir(), "none.p8"),
		"not pem":      "-----BEGIN nothing",
		"not pkcs8":    string(pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: []byte("junk")})),
		"rsa key":      string(pem.EncodeToMemory(&pem.Block{Type: "PRIVATE KEY", Bytes: der})),
	} {
		setApple(t, v)
		if loadAppleRevoker(a) != nil {
			t.Errorf("%s: accepted", name)
		}
	}
	setApple(t, p)
	t.Setenv("WAYPOINTS_APPLE_TEAM_ID", "")
	if loadAppleRevoker(a) != nil {
		t.Error("partial configuration accepted")
	}
}

type roundTrip func(*http.Request) (*http.Response, error)

func (f roundTrip) RoundTrip(r *http.Request) (*http.Response, error) { return f(r) }

func reply(code int, body string) *http.Response {
	return &http.Response{StatusCode: code, Body: io.NopCloser(strings.NewReader(body)), Header: http.Header{}}
}

// fakeApple answers /auth/token and /auth/revoke and checks what the gateway sends.
func fakeApple(t *testing.T, r *appleRevoker, tokenCode int, tokenBody string, revokeCode int) *[]string {
	var calls []string
	r.client = &http.Client{Transport: roundTrip(func(req *http.Request) (*http.Response, error) {
		if req.URL.Host != "appleid.apple.com" || req.Header.Get("Content-Type") != "application/x-www-form-urlencoded" {
			t.Errorf("request %s %v", req.URL, req.Header)
		}
		if err := req.ParseForm(); err != nil {
			t.Fatal(err)
		}
		f := req.PostForm
		if f.Get("client_id") != "app.waypoints.ios" {
			t.Errorf("client_id %q", f.Get("client_id"))
		}
		// The client secret is an ES256 JWT for Apple, signed with the key.
		var c jwt.RegisteredClaims
		tok, err := jwt.ParseWithClaims(f.Get("client_secret"), &c, func(*jwt.Token) (any, error) { return &r.key.PublicKey, nil },
			jwt.WithValidMethods([]string{"ES256"}), jwt.WithAudience("https://appleid.apple.com"), jwt.WithIssuer("TEAM123"))
		if err != nil || tok.Header["kid"] != "KEY123" || c.Subject != "app.waypoints.ios" ||
			c.ExpiresAt.Sub(c.IssuedAt.Time) != 180*24*time.Hour {
			t.Errorf("client secret: %v %+v %v", err, c, tok.Header)
		}
		calls = append(calls, req.URL.Path)
		switch req.URL.Path {
		case "/auth/token":
			if f.Get("code") != "the-code" || f.Get("grant_type") != "authorization_code" {
				t.Errorf("token form %v", f)
			}
			return reply(tokenCode, tokenBody), nil
		case "/auth/revoke":
			if f.Get("token") != "rt-1" || f.Get("token_type_hint") != "refresh_token" {
				t.Errorf("revoke form %v", f)
			}
			return reply(revokeCode, ""), nil
		}
		t.Errorf("unexpected path %s", req.URL.Path)
		return reply(404, ""), nil
	})}
	return &calls
}

func TestRevokeApple(t *testing.T) {
	_, p := ecPEM(t)
	setApple(t, p)
	a := newApp(t, "")
	s := app.MustLookup[*Service](a)
	if s.apple == nil {
		t.Fatal("revoker not loaded")
	}
	u := newUser()

	cases := []struct {
		name       string
		tokenCode  int
		tokenBody  string
		revokeCode int
		code       int
		calls      int
	}{
		{"ok", 200, `{"refresh_token":"rt-1"}`, 200, 204, 2},
		{"token rejected", 400, `{"error":"invalid_grant"}`, 200, 502, 1},
		{"no refresh token", 200, `{"access_token":"x"}`, 200, 502, 1},
		{"token not json", 200, `<html>`, 200, 502, 1},
		{"revoke rejected", 200, `{"refresh_token":"rt-1"}`, 500, 502, 2},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			calls := fakeApple(t, s.apple, tc.tokenCode, tc.tokenBody, tc.revokeCode)
			got := do(t, a, "POST", "/v1/apple/revoke", u, `{"authorization_code":"the-code"}`)
			if got.code != tc.code || len(*calls) != tc.calls {
				t.Fatalf("code %d (%s), calls %v", got.code, got.body, *calls)
			}
			if tc.code == 502 && got.errMsg(t) != "apple revocation failed" {
				t.Fatalf("body %s", got.body)
			}
		})
	}

	s.apple.client = &http.Client{Transport: roundTrip(func(*http.Request) (*http.Response, error) {
		return nil, context.DeadlineExceeded
	})}
	expect(t, do(t, a, "POST", "/v1/apple/revoke", u, `{"authorization_code":"the-code"}`), 502, "apple revocation failed")

	for _, body := range []string{`{}`, `{"authorization_code":""}`, `{"authorization_code":"` + strings.Repeat("x", 2049) + `"}`, `{"code":"x"}`} {
		expect(t, do(t, a, "POST", "/v1/apple/revoke", u, body), 400, "bad body")
	}
}

func TestRevokeAppleUnconfigured(t *testing.T) {
	a := newApp(t, "")
	expect(t, do(t, a, "POST", "/v1/apple/revoke", newUser(), `{"authorization_code":"x"}`), 503, "apple revocation not configured")
}

func TestAppleErrorText(t *testing.T) {
	err := errApple("token", 400, []byte(`{"error":"invalid_client"}`))
	if err.Error() != "apple token: http Bad Request" || strings.Contains(err.Error(), "invalid_client") {
		t.Fatalf("%q", err)
	}
}
