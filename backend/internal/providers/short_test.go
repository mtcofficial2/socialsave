package providers

import (
	"context"
	"github.com/aviation256444-boop/socialsave/backend/internal/config"
	"strings"
	"testing"
)

func TestLargeShortReplayBudget(t *testing.T) {
	t.Setenv("SOCIALSAVE_NO_EXTRACT_CACHE", "")
	cfg := config.Config{LocalEngine: true}
	calls := 0
	payload := strings.Replace(fixtureJSON, "sample", strings.Repeat("x", 12<<20), 1)
	r := &Runner{bin: "fixture"}
	r.execute = func(context.Context, []string, string, string, *ProgressTracker) (string, string, error) {
		calls++
		return payload, "", nil
	}
	extract := func(page string) {
		t.Helper()
		if _, err := r.Extract(context.Background(), page, cfg); err != nil {
			t.Fatal(err)
		}
	}
	extract(shortPage)
	extract(shortPage)
	if calls != 1 || r.replay(keyFor(shortPage, cfg)) == nil {
		t.Fatal("large Short extracted twice")
	}
	extract(shortPage + "?two")
	extract(shortPage + "?three")
	if len(r.cache.entries) != 2 || r.replay(keyFor(shortPage+"?three", cfg)) == nil {
		t.Fatal("aggregate cache budget")
	}
	payload = strings.Replace(fixtureJSON, "sample", strings.Repeat("x", 16<<20), 1)
	extract(shortPage + "?oversize")
	if r.cache.lookup(keyFor(shortPage+"?oversize", cfg)) != nil {
		t.Fatal("oversize entry cached")
	}
}

func TestPortraitShort1080(t *testing.T) {
	info, err := decodeInfo(`{"formats":[{"width":480,"height":854,"vcodec":"avc1","acodec":"aac","url":"https://example.org/small"},{"width":1080,"height":1920,"vcodec":"avc1","acodec":"none","url":"https://example.org/large"}]}`)
	if err != nil {
		t.Fatal(err)
	}
	found := false
	for _, f := range BuildFormats(info) {
		if f.ID == "2160p" {
			t.Fatal("portrait incorrectly labeled 4K")
		}
		if f.ID == "1080p" && f.Width != nil && *f.Width == 1080 && f.Height != nil && *f.Height == 1920 {
			found = true
		}
	}
	if !found {
		t.Fatal("portrait dimensions missing")
	}
	if _, ok, err := directFromInfo(info, shortPage, "1080p", "short", config.Config{LocalEngine: true}); ok || err != nil {
		t.Fatal("small direct file masked portrait video")
	}
	selector := FormatSelector("1080p", true, 1080)
	if !strings.HasPrefix(selector, "bv*[width<=1080][height>1080][vcodec^=avc1]+ba[acodec^=mp4a]/") || !strings.Contains(selector, "bv*[height<=1080][height>=756]") {
		t.Fatal(selector)
	}
}
