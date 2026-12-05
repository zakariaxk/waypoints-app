package app

import (
	"log/slog"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

var configVars = []string{
	"WAYPOINTS_ENV", "WAYPOINTS_ADDR", "PORT", "WAYPOINTS_METRICS_ADDR", "WAYPOINTS_NODE", "WAYPOINTS_LOG_LEVEL",
	"WAYPOINTS_LOG_FORMAT", "WAYPOINTS_SHUTDOWN_TIMEOUT", "SUPABASE_URL", "DATABASE_URL", "NATS_URL",
	"LIVEKIT_URL", "LIVEKIT_API_KEY", "LIVEKIT_API_SECRET", "APNS_KEY_ID", "APNS_TEAM_ID", "APNS_KEY_PATH",
	"APNS_TOPIC", "WAYPOINTS_INTERNAL_SECRET", "WAYPOINTS_BENCH_SECRET", "WAYPOINTS_MAX_CONNS",
}

// cleanEnv unsets every config variable for the test and points the env file
// at a path that does not exist inside an empty working directory.
func cleanEnv(t *testing.T) {
	t.Helper()
	for _, k := range append(configVars, "WAYPOINTS_ENV_FILE") {
		t.Setenv(k, "")
		os.Unsetenv(k)
	}
	t.Chdir(t.TempDir())
}

func TestLoadConfigDefaultsFailClosedToProd(t *testing.T) {
	cleanEnv(t)
	c, err := LoadConfig()
	if c.Env != "prod" {
		t.Fatalf("Env = %q, want prod", c.Env)
	}
	if err == nil {
		t.Fatal("prod without required vars must fail")
	}
	for _, want := range []string{"SUPABASE_URL", "DATABASE_URL", "WAYPOINTS_INTERNAL_SECRET"} {
		if !strings.Contains(err.Error(), want) {
			t.Errorf("error %q does not name %s", err, want)
		}
	}
}

func TestLoadConfigDevDefaults(t *testing.T) {
	cleanEnv(t)
	t.Setenv("WAYPOINTS_ENV", "dev")
	c, err := LoadConfig()
	if err != nil {
		t.Fatal(err)
	}
	host, _ := os.Hostname()
	if host == "" {
		host = "gateway"
	}
	want := Config{Env: "dev", Addr: ":8080", MetricsAddr: "127.0.0.1:9090", Node: host, LogLevel: slog.LevelInfo,
		LogFormat: "text", ShutdownTimeout: 5 * time.Second, MaxConns: 65536}
	if c != want {
		t.Fatalf("got %+v\nwant %+v", c, want)
	}
	if c.IsBench() {
		t.Fatal("dev is not bench")
	}
}

func TestLoadConfigProdComplete(t *testing.T) {
	cleanEnv(t)
	t.Setenv("WAYPOINTS_ENV", "prod")
	t.Setenv("SUPABASE_URL", "https://x.supabase.co")
	t.Setenv("DATABASE_URL", "postgres://u:p@db.example.com:5432/postgres")
	t.Setenv("WAYPOINTS_INTERNAL_SECRET", "s")
	t.Setenv("WAYPOINTS_BENCH_SECRET", "leak")
	t.Setenv("PORT", "9999")
	t.Setenv("WAYPOINTS_LOG_LEVEL", "debug")
	t.Setenv("WAYPOINTS_MAX_CONNS", "10")
	t.Setenv("WAYPOINTS_SHUTDOWN_TIMEOUT", "2s")
	c, err := LoadConfig()
	if err != nil {
		t.Fatal(err)
	}
	if c.BenchSecret != "" {
		t.Error("bench secret must be dropped outside bench")
	}
	if c.Addr != ":9999" || c.LogFormat != "json" || c.LogLevel != slog.LevelDebug || c.MaxConns != 10 || c.ShutdownTimeout != 2*time.Second {
		t.Errorf("got %+v", c)
	}
	t.Setenv("WAYPOINTS_ADDR", "127.0.0.1:1")
	if c, _ := LoadConfig(); c.Addr != "127.0.0.1:1" {
		t.Errorf("WAYPOINTS_ADDR must win over PORT, got %q", c.Addr)
	}
}

func TestLoadConfigBench(t *testing.T) {
	cleanEnv(t)
	t.Setenv("WAYPOINTS_ENV", "bench")
	t.Setenv("WAYPOINTS_BENCH_SECRET", "k")
	c, err := LoadConfig()
	if err != nil || c.BenchSecret != "k" || !c.IsBench() || c.LogFormat != "json" {
		t.Fatalf("got %+v, %v", c, err)
	}
	t.Setenv("SUPABASE_URL", "http://127.0.0.1:54321")
	if _, err := LoadConfig(); err == nil || !strings.Contains(err.Error(), "bench requires") {
		t.Fatalf("bench with SUPABASE_URL: %v", err)
	}
}

func TestLoadConfigBadValues(t *testing.T) {
	cases := []struct {
		key, val, want string
	}{
		{"WAYPOINTS_ENV", "staging", "want dev, bench, or prod"},
		{"WAYPOINTS_MAX_CONNS", "lots", "WAYPOINTS_MAX_CONNS"},
		{"WAYPOINTS_MAX_CONNS", "-1", "want 0 (no cap)"},
		{"WAYPOINTS_LOG_LEVEL", "loud", "WAYPOINTS_LOG_LEVEL"},
		{"WAYPOINTS_LOG_FORMAT", "xml", "want text or json"},
		{"WAYPOINTS_SHUTDOWN_TIMEOUT", "soon", "WAYPOINTS_SHUTDOWN_TIMEOUT"},
		{"WAYPOINTS_SHUTDOWN_TIMEOUT", "0s", "positive duration"},
		{"DATABASE_URL", "postgres://u@db.example.com/x", "not loopback"},
		{"DATABASE_URL", "host=10.0.0.5 dbname=x", "not loopback"},
	}
	for _, tc := range cases {
		t.Run(tc.key+"="+tc.val, func(t *testing.T) {
			cleanEnv(t)
			if tc.key != "WAYPOINTS_ENV" {
				t.Setenv("WAYPOINTS_ENV", "dev")
			}
			t.Setenv(tc.key, tc.val)
			_, err := LoadConfig()
			if err == nil || !strings.Contains(err.Error(), tc.want) {
				t.Fatalf("err = %v, want it to contain %q", err, tc.want)
			}
		})
	}
}

func TestLoadConfigLocalDatabaseAllowedInDev(t *testing.T) {
	cleanEnv(t)
	t.Setenv("WAYPOINTS_ENV", "dev")
	t.Setenv("DATABASE_URL", "postgresql://postgres:postgres@127.0.0.1:54322/postgres")
	if _, err := LoadConfig(); err != nil {
		t.Fatal(err)
	}
}

func TestDotEnv(t *testing.T) {
	cleanEnv(t)
	t.Setenv("WAYPOINTS_NODE", "from-real-env")
	t.Setenv("FOO_TEST_A", "")
	os.Unsetenv("FOO_TEST_A")
	t.Setenv("FOO_TEST_B", "")
	os.Unsetenv("FOO_TEST_B")
	t.Setenv("FOO_TEST_C", "")
	os.Unsetenv("FOO_TEST_C")
	err := os.WriteFile(".env", []byte(`# comment

WAYPOINTS_ENV=dev
export FOO_TEST_A="quoted value"
FOO_TEST_B = 'single'
FOO_TEST_C="unbalanced'
WAYPOINTS_NODE=from-file
`), 0o600)
	if err != nil {
		t.Fatal(err)
	}
	c, err := LoadConfig()
	if err != nil {
		t.Fatal(err)
	}
	if c.Env != "dev" || c.Node != "from-real-env" {
		t.Errorf("Env=%q Node=%q", c.Env, c.Node)
	}
	for k, want := range map[string]string{"FOO_TEST_A": "quoted value", "FOO_TEST_B": "single", "FOO_TEST_C": `"unbalanced'`} {
		if got := os.Getenv(k); got != want {
			t.Errorf("%s = %q, want %q", k, got, want)
		}
	}
}

func TestDotEnvErrors(t *testing.T) {
	cleanEnv(t)
	if err := os.WriteFile(".env", []byte("NOEQUALS\n"), 0o600); err != nil {
		t.Fatal(err)
	}
	if _, err := LoadConfig(); err == nil || !strings.Contains(err.Error(), ".env:1: want KEY=VALUE") {
		t.Fatalf("err = %v", err)
	}
	t.Setenv("WAYPOINTS_ENV_FILE", filepath.Join(t.TempDir(), "missing.env"))
	if _, err := LoadConfig(); err == nil || !strings.Contains(err.Error(), "env file") {
		t.Fatalf("explicit missing env file must fail, got %v", err)
	}
}

func TestDBHost(t *testing.T) {
	cases := map[string]string{
		"":                                       "",
		"   ":                                    "",
		"postgres://u:p@LocalHost:5432/db":       "localhost",
		"postgresql://u@127.0.0.1/db?ssl=off":    "127.0.0.1",
		"postgres://[::1]:5432/db":               "::1",
		"postgres://u:p@w@db.example.com:5432/x": "db.example.com",
		"postgres://db.example.com":              "db.example.com",
		"host=db.example.com port=5432":          "db.example.com",
		"dbname=x host='LOCALHOST' host=other":   "localhost",
		"dbname=x":                               "",
	}
	for in, want := range cases {
		if got := dbHost(in); got != want {
			t.Errorf("dbHost(%q) = %q, want %q", in, got, want)
		}
	}
	for _, h := range []string{"localhost", "127.0.0.1", "::1", "0.0.0.0", "host.docker.internal"} {
		if !localDBHost(h) {
			t.Errorf("%s should be local", h)
		}
	}
	if localDBHost("db.example.com") || localDBHost("") {
		t.Error("remote host reported local")
	}
}

func TestEnvHelpers(t *testing.T) {
	t.Setenv("T_STR", "  v  ")
	t.Setenv("T_EMPTY", "   ")
	if Env("T_STR", "d") != "v" || Env("T_EMPTY", "d") != "d" || Env("T_UNSET_XYZ", "d") != "d" {
		t.Error("Env")
	}

	t.Setenv("T_INT", "42")
	if n, err := EnvInt("T_INT", 1); n != 42 || err != nil {
		t.Error("EnvInt", n, err)
	}
	if n, err := EnvInt("T_EMPTY", 7); n != 7 || err != nil {
		t.Error("EnvInt default", n, err)
	}
	t.Setenv("T_INT", "4x")
	if n, err := EnvInt("T_INT", 7); n != 7 || err == nil {
		t.Error("EnvInt bad", n, err)
	}

	for v, want := range map[string]bool{"1": true, "TRUE": true, "yes": true, "on": true, "0": false, "false": false, "No": false, "off": false} {
		t.Setenv("T_BOOL", v)
		if got, err := EnvBool("T_BOOL", !want); got != want || err != nil {
			t.Errorf("EnvBool(%q) = %v, %v", v, got, err)
		}
	}
	if got, err := EnvBool("T_EMPTY", true); !got || err != nil {
		t.Error("EnvBool default")
	}
	t.Setenv("T_BOOL", "maybe")
	if got, err := EnvBool("T_BOOL", true); !got || err == nil || !strings.Contains(err.Error(), "maybe") {
		t.Error("EnvBool bad", got, err)
	}

	t.Setenv("T_DUR", "150ms")
	if d, err := EnvDuration("T_DUR", time.Second); d != 150*time.Millisecond || err != nil {
		t.Error("EnvDuration", d, err)
	}
	if d, err := EnvDuration("T_EMPTY", time.Second); d != time.Second || err != nil {
		t.Error("EnvDuration default", d, err)
	}
	t.Setenv("T_DUR", "5")
	if d, err := EnvDuration("T_DUR", time.Second); d != time.Second || err == nil {
		t.Error("EnvDuration bad", d, err)
	}
}
