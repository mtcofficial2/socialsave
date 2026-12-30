package providers

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"slices"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/aviation256444-boop/socialsave/backend/internal/config"
)

const shortPage = "https://youtube.com/shorts/abcdefghijk"
const fixtureJSON = `{"id":"abcdefghijk","title":"sample","extractor_key":"Youtube","formats":[{"height":1080,"url":"https://example.org/video?expire=4102444800","http_headers":{"A":"one"}}]}`

func TestPreparedStreams(t *testing.T) {
	t.Setenv("SOCIALSAVE_NO_EXTRACT_CACHE", "")
	ctx := context.Background()
	cfg := config.Config{LocalEngine: true, MaxDownloadBytes: 12345}
	key := keyFor(shortPage, cfg)
	var calls int
	r := &Runner{bin: "fixture"}
	r.execute = func(_ context.Context, a []string, d, input string, _ *ProgressTracker) (string, string, error) {
		calls++
		if calls == 1 {
			return fixtureJSON, "", nil
		}
		if calls <= 3 {
			if input != fixtureJSON || !slices.Contains(a, "--load-info-json") || slices.Contains(a, shortPage) {
				t.Fatal("missing stdin replay")
			}
			if calls == 2 {
				return "https://example.org/video", "", nil
			}
			return "", "403 Forbidden", errors.New("expired")
		}
		if calls != 4 || input != "" || a[len(a)-1] != shortPage || !slices.Contains(a, "12345") {
			t.Fatal("bad refresh")
		}
		return "", "", os.WriteFile(filepath.Join(d, "sample.mp4"), []byte("ok"), 0600)
	}
	if _, err := r.Extract(ctx, shortPage, cfg); err != nil {
		t.Fatal(err)
	}
	if _, err := r.mediaURLs(ctx, shortPage, r.replay(key)); err != nil {
		t.Fatal(err)
	}
	if _, err := r.Download(ctx, shortPage, "1080p", cfg, t.TempDir(), nil); err != nil {
		t.Fatal(err)
	}
	if calls != 4 || r.replay(key) != nil {
		t.Fatal("stale snapshot retained")
	}
}

func TestConcurrentExtractIsolation(t *testing.T) {
	t.Setenv("SOCIALSAVE_NO_EXTRACT_CACHE", "")
	cfg := config.Config{LocalEngine: true}
	var calls atomic.Int32
	r := &Runner{bin: "fixture"}
	started, release := make(chan struct{}), make(chan struct{})
	r.execute = func(context.Context, []string, string, string, *ProgressTracker) (string, string, error) {
		if calls.Add(1) == 1 {
			close(started)
		}
		<-release
		return fixtureJSON, "", nil
	}
	var wg sync.WaitGroup
	for i := 0; i < 8; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			info, err := r.Extract(context.Background(), shortPage, cfg)
			if err != nil {
				t.Error(err)
				return
			}
			if info.Formats[0].HTTPHeaders["A"] != "one" {
				t.Error("shared mutation")
			}
			info.Formats[0].HTTPHeaders["A"] = "changed"
		}()
	}
	<-started
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	if _, err := r.Extract(ctx, shortPage, cfg); err == nil {
		t.Error("ignored cancellation")
	}
	close(release)
	wg.Wait()
	k := keyFor(shortPage, cfg)
	if calls.Load() != 1 || r.replay(k) == nil || r.replay(keyFor(shortPage+"?x", cfg)) != nil || new(Runner).replay(k) != nil {
		t.Fatal("incorrect reuse")
	}
	cfg.MaxDownloadBytes++
	if r.replay(keyFor(shortPage, cfg)) != nil {
		t.Fatal("different limit")
	}
	t.Setenv("SOCIALSAVE_NO_EXTRACT_CACHE", "1")
	if r.replay(k) != nil {
		t.Fatal("ignored bypass")
	}
}

func TestExpiryMargin(t *testing.T) {
	now := time.Unix(1000, 0)
	for v, want := range map[string]time.Duration{"1029": -time.Second, "1090": time.Minute, "bad": 0, "9999": 3 * time.Minute} {
		info := mediaInfo{Formats: []mediaInfo{{URL: "https://example.org/?expire=" + v}}}
		if got := validUntil(info, now).Sub(now); got != want {
			t.Errorf("%s got %v", v, got)
		}
	}
}
