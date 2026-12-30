package providers

import (
	"context"
	"errors"
	"sync"
	"sync/atomic"
	"testing"

	"github.com/aviation256444-boop/socialsave/backend/internal/config"
)

func TestPreviewStatusOutput(t *testing.T) {
	t.Setenv("SOCIALSAVE_NO_EXTRACT_CACHE", "")
	cfg := config.Config{LocalEngine: true}
	calls := 0
	r := &Runner{bin: "fixture"}
	r.execute = func(context.Context, []string, string, string, *ProgressTracker) (string, string, error) {
		calls++
		return "[youtube] Downloading webpage\r\n[info] Selected format\n" + fixtureJSON + "\r\n", "", nil
	}
	if _, err := r.Extract(context.Background(), shortPage, cfg); err != nil {
		t.Fatal(err)
	}
	s := r.replay(keyFor(shortPage, cfg))
	if calls != 1 || s == nil || s.data != fixtureJSON {
		t.Fatal("unexpected re-extraction or replay data")
	}
	for _, invalid := range []string{fixtureJSON + "\n" + fixtureJSON, "not status\n" + fixtureJSON, "[info] empty\n", fixtureJSON + "\njunk"} {
		if _, ok := decodeShortOutput(shortPayload(invalid)); ok {
			t.Fatal("accepted ambiguous JSON")
		}
	}
}

// Done is evaluated when the waiter reaches the pending lookup's select.
type joinedLookup struct {
	context.Context
	once   sync.Once
	joined chan struct{}
}

func (c *joinedLookup) Done() <-chan struct{} {
	c.once.Do(func() { close(c.joined) })
	return c.Context.Done()
}

func TestConcurrentShortRefusal(t *testing.T) {
	t.Setenv("SOCIALSAVE_NO_EXTRACT_CACHE", "")
	cfg := config.Config{LocalEngine: true}
	var calls atomic.Int32
	started, release := make(chan struct{}), make(chan struct{})
	r := &Runner{bin: "fixture"}
	r.execute = func(context.Context, []string, string, string, *ProgressTracker) (string, string, error) {
		if calls.Add(1) == 1 {
			close(started)
			<-release
		}
		return "", "Sign in to confirm you are not a bot", errors.New("refused")
	}
	result := make(chan error, 2)
	lookup := func(ctx context.Context) { _, err := r.Extract(ctx, shortPage, cfg); result <- err }
	go lookup(context.Background())
	<-started
	waiter := &joinedLookup{Context: context.Background(), joined: make(chan struct{})}
	go lookup(waiter)
	<-waiter.joined
	close(release)
	a, b := <-result, <-result
	if a == nil || b == nil || a == b || a.Error() != b.Error() || calls.Load() != 1 {
		t.Fatal("refusal not isolated or repeated")
	}
	lookup(context.Background())
	if <-result == nil || calls.Load() != 2 {
		t.Fatal("refusal cached after completion")
	}
}
