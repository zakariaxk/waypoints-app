// Command guides is the offline scrape pipeline for KNW-5 (docs/PRD.md section
// 8.10 W13-C): it fetches a forum install thread or manual page, extracts facts
// heuristically, and emits a draft repair guide JSON for a curator to review.
// Nothing is auto-published; --emit-sql only prints an INSERT for review.
//
//	go run . -url https://example.com/install-thread -make BMW -model "E46 330i" -task "brake pad replacement"
//	go run . -file fixture.html -make Mazda -task "oil change" -emit-sql
package main

import (
	"context"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"log"
	"os"
	"os/signal"
	"strings"
	"unicode/utf8"
)

type part struct {
	Name        string `json:"name"`
	EstCostLow  int    `json:"est_cost_cents_low"`
	EstCostHigh int    `json:"est_cost_cents_high"`
	PartNumber  string `json:"part_number,omitempty"`
}

type guide struct {
	Task       string   `json:"task"`
	Make       string   `json:"make"`
	Model      string   `json:"model,omitempty"`
	Difficulty int      `json:"difficulty"`
	TimeMin    int      `json:"time_min"`
	TimeMax    int      `json:"time_max"`
	Tools      []string `json:"tools"`
	Parts      []part   `json:"parts"`
	Steps      []string `json:"steps"`
	Tradeoffs  []string `json:"tradeoffs"`
	Mistakes   []string `json:"mistakes"`
	Sources    []string `json:"sources"`
}

func main() {
	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt)
	defer stop()
	if err := run(ctx, os.Args[1:], os.Stdout); err != nil {
		log.Fatal("guides: ", err)
	}
}

func run(ctx context.Context, args []string, stdout io.Writer) error {
	fs := flag.NewFlagSet("guides", flag.ContinueOnError)
	rawURL := fs.String("url", "", "page to scrape (http/https or file://)")
	file := fs.String("file", "", "read HTML from a local file instead of fetching")
	out := fs.String("out", "", "write the draft JSON here (default: stdout)")
	make_ := fs.String("make", "", "vehicle make the guide applies to")
	model := fs.String("model", "", "optional model/variant")
	task := fs.String("task", "", "task title, e.g. \"front brake pad replacement\"")
	difficulty := fs.Int("difficulty", 3, "difficulty 1-5")
	timeMin := fs.Int("time-min", 30, "estimated minutes, low")
	timeMax := fs.Int("time-max", 120, "estimated minutes, high")
	emitSQL := fs.Bool("emit-sql", false, "also print an INSERT INTO public.repair_guides statement")
	dedupe := fs.Bool("dedupe", false, "with -emit-sql and DATABASE_URL set, refuse to emit if a guide with the same (make, task) exists")
	if err := fs.Parse(args); err != nil {
		return err
	}

	// The public.repair_guides checks, so a draft never fails at apply time.
	switch {
	case *rawURL == "" && *file == "":
		return errors.New("-url or -file is required")
	case *make_ == "" || *task == "":
		return errors.New("-make and -task are required")
	case utf8.RuneCountInString(*task) < 3 || utf8.RuneCountInString(*task) > 120:
		return errors.New("-task must be 3 to 120 characters")
	case utf8.RuneCountInString(*make_) > 40 || utf8.RuneCountInString(*model) > 60:
		return errors.New("-make is at most 40 characters and -model at most 60")
	case *difficulty < 1 || *difficulty > 5:
		return errors.New("-difficulty must be 1 to 5")
	case *timeMin <= 0 || *timeMax < *timeMin:
		return errors.New("-time-min must be positive and -time-max at least -time-min")
	}

	var body []byte
	var err error
	source := *rawURL
	switch {
	case *file != "":
		body, err = os.ReadFile(*file)
		if source == "" {
			source = "file://" + *file
		}
	case strings.HasPrefix(*rawURL, "file://"):
		body, err = os.ReadFile(strings.TrimPrefix(*rawURL, "file://"))
	default:
		body, err = fetch(ctx, *rawURL)
	}
	if err != nil {
		return err
	}

	facts := extract(htmlText(string(body)))
	g := &guide{
		Task:       *task,
		Make:       *make_,
		Model:      *model,
		Difficulty: *difficulty,
		TimeMin:    *timeMin,
		TimeMax:    *timeMax,
		Tools:      orEmpty(facts.tools),
		Parts:      orEmpty(facts.parts),
		Steps:      facts.steps,
		Tradeoffs:  orEmpty(facts.tradeoffs),
		Mistakes:   orEmpty(facts.cautions),
		Sources:    []string{source},
	}
	if len(g.Steps) == 0 {
		// Thin extraction: skeleton TODOs for the curator, never scraped prose.
		g.Steps = []string{"TODO(curator): describe the procedure", "TODO(curator): reassembly and torque specs"}
	}

	doc, err := json.MarshalIndent(g, "", "  ")
	if err != nil {
		return err
	}
	if *out != "" {
		if err := os.WriteFile(*out, append(doc, '\n'), 0o644); err != nil {
			return err
		}
		log.Printf("wrote %s", *out)
	} else {
		fmt.Fprintln(stdout, string(doc))
	}

	if *emitSQL {
		sqlText, err := guideSQL(g, *dedupe)
		if err != nil {
			return err
		}
		fmt.Fprintln(stdout, sqlText)
	}
	return nil
}

// orEmpty keeps JSON arrays as [] rather than null.
func orEmpty[T any](s []T) []T {
	if s == nil {
		return []T{}
	}
	return s
}
