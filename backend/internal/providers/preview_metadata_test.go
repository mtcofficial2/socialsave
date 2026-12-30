package providers

import (
	"context"
	"errors"
	"reflect"
	"slices"
	"strings"
	"testing"

	"github.com/aviation256444-boop/socialsave/backend/internal/config"
)

func TestShortMetadataScope(t *testing.T) {
	cfg := config.Config{LocalEngine: true, MaxDownloadBytes: 12345}
	args := extractArgs(shortPage, cfg)
	if args[0] != "--print" || args[1] != shortInfoTemplate {
		t.Fatal(args)
	}
	fields := strings.Split(strings.TrimSuffix(strings.TrimPrefix(args[1], "%(.{"), "})j"), ",")
	typ := reflect.TypeOf(mediaInfo{})
	for i := 0; i < typ.NumField(); i++ {
		field := typ.Field(i).Tag.Get("json")
		if !slices.Contains(fields, field) {
			t.Errorf("missing %s", field)
		}
	}
	if slices.Contains(fields, "automatic_captions") {
		t.Fatal("unneeded caption payload")
	}
	for _, arg := range []string{"--no-cache-dir", "--ignore-config", "--no-playlist", "--skip-download", "12345"} {
		if !slices.Contains(args, arg) {
			t.Errorf("missing %s", arg)
		}
	}
	for _, page := range []string{"https://youtube.com.example.org/shorts/abcdefghijk", "https://youtube.com/watch?v=abcdefghijk", "https://example.com/?q=youtube.com/shorts/abcdefghijk"} {
		if extractArgs(page, cfg)[0] != "--dump-single-json" {
			t.Error(page)
		}
	}
	cfg.LocalEngine = false
	if extractArgs(shortPage, cfg)[0] != "--dump-single-json" {
		t.Fatal("hosted extraction changed")
	}
}

func TestShortMetadataFallback(t *testing.T) {
	t.Setenv("SOCIALSAVE_NO_EXTRACT_CACHE", "")
	for _, refused := range []bool{false, true} {
		calls := 0
		r := &Runner{bin: "fixture"}
		r.execute = func(_ context.Context, a []string, _, _ string, _ *ProgressTracker) (string, string, error) {
			calls++
			if calls == 1 {
				if refused {
					return "", "Private video", errors.New("unavailable")
				}
				return "NA", "", nil
			}
			if a[0] != "--dump-single-json" || a[len(a)-1] != shortPage {
				t.Fatal("invalid fallback")
			}
			return fixtureJSON, "", nil
		}
		cfg := config.Config{LocalEngine: true}
		info, err := r.Extract(context.Background(), shortPage, cfg)
		if refused {
			if err == nil || calls != 1 || r.replay(keyFor(shortPage, cfg)) != nil {
				t.Fatal("retried or cached refusal")
			}
		} else if err != nil || calls != 2 || info.Title != "sample" || r.replay(keyFor(shortPage, cfg)) == nil {
			t.Fatal("missing full metadata fallback")
		}
	}
}
