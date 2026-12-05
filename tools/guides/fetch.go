package main

import (
	"bufio"
	"context"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strings"
	"sync"
	"time"
)

var (
	client    = &http.Client{Timeout: 30 * time.Second}
	rateMu    sync.Mutex
	lastFetch time.Time
	robotsMu  sync.Mutex
	robots    = map[string][]string{} // scheme://host -> Disallow prefixes that apply to us
)

// fetch GETs rawURL politely: robots.txt checked once per host and requests are
// spaced at least a second apart.
func fetch(ctx context.Context, rawURL string) ([]byte, error) {
	u, err := url.Parse(rawURL)
	if err != nil {
		return nil, err
	}
	if err := allowRobots(ctx, u); err != nil {
		return nil, err
	}
	rateMu.Lock()
	if d := time.Since(lastFetch); d < time.Second {
		time.Sleep(time.Second - d)
	}
	lastFetch = time.Now()
	rateMu.Unlock()

	req, err := http.NewRequestWithContext(ctx, http.MethodGet, rawURL, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("User-Agent", "waypoints-guides-drafter/1 (offline curation tool)")
	resp, err := client.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("%s: %s", rawURL, resp.Status)
	}
	return io.ReadAll(io.LimitReader(resp.Body, 4<<20))
}

// allowRobots fetches the host's robots.txt once and reports whether this agent may GET
// the path. An unreachable or missing robots.txt allows everything.
func allowRobots(ctx context.Context, u *url.URL) error {
	host := u.Scheme + "://" + u.Host
	robotsMu.Lock()
	rules, seen := robots[host]
	robotsMu.Unlock()
	if !seen {
		req, err := http.NewRequestWithContext(ctx, http.MethodGet, host+"/robots.txt", nil)
		if err != nil {
			return err
		}
		if resp, err := client.Do(req); err == nil {
			if resp.StatusCode == http.StatusOK {
				rules = parseRobots(io.LimitReader(resp.Body, 1<<20))
			}
			resp.Body.Close()
		}
		robotsMu.Lock()
		robots[host] = rules
		robotsMu.Unlock()
	}
	for _, d := range rules {
		if strings.HasPrefix(u.Path, d) {
			return fmt.Errorf("robots.txt disallows %s", u.Path)
		}
	}
	return nil
}

// parseRobots returns the Disallow prefixes of every group naming "*" or waypoints. A
// group is a run of User-agent lines and the rules after it.
func parseRobots(r io.Reader) []string {
	var out []string
	applies, inRules := false, false
	sc := bufio.NewScanner(r)
	for sc.Scan() {
		line, _, _ := strings.Cut(sc.Text(), "#")
		k, v, found := strings.Cut(line, ":")
		if !found {
			continue
		}
		k = strings.ToLower(strings.TrimSpace(k))
		v = strings.TrimSpace(v)
		switch k {
		case "user-agent":
			if inRules { // a new group starts
				applies, inRules = false, false
			}
			applies = applies || v == "*" || strings.Contains(strings.ToLower(v), "waypoints")
		case "disallow":
			inRules = true
			if applies && v != "" {
				out = append(out, v)
			}
		default:
			inRules = true
		}
	}
	return out
}
