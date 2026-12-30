package providers

import (
	"context"
	"net/url"
	"os"
	"strconv"
	"sync"
	"time"

	"github.com/aviation256444-boop/socialsave/backend/internal/config"
	"github.com/aviation256444-boop/socialsave/backend/internal/errs"
)

// Large Shorts can exceed 11 MiB. Keep the previous aggregate payload ceiling.
const (
	maxSnapshotBytes = 16 << 20
	maxCacheBytes    = 32 << 20
	maxSnapshots     = 16
)

// Each registry owns a runner. Keep exact URLs (including query strings)
// separate, and never replay metadata outside the desktop engine.
type extractKey struct {
	page  string
	limit int64
	local bool
}
type snapshot struct {
	data  string
	until time.Time
}

// Share a mapped refusal only with requests already waiting on this lookup.
// Closing done publishes the result. No failure survives in the cache.
type lookupFlight struct {
	done    chan struct{}
	failure *errs.Error
}

type extractionCache struct {
	sync.Mutex
	entries map[extractKey]*snapshot
	pending map[extractKey]*lookupFlight
}

func keyFor(page string, cfg config.Config) extractKey {
	return extractKey{page, cfg.MaxDownloadBytes, cfg.LocalEngine}
}
func (c *extractionCache) lookup(k extractKey) *snapshot {
	c.Lock()
	defer c.Unlock()
	if os.Getenv("SOCIALSAVE_NO_EXTRACT_CACHE") == "1" {
		return nil
	}
	s := c.entries[k]
	if s != nil && !time.Now().Before(s.until) {
		delete(c.entries, k)
		return nil
	}
	return s
}
func (c *extractionCache) discard(k extractKey, s *snapshot) {
	c.Lock()
	defer c.Unlock()
	if c.entries[k] == s {
		delete(c.entries, k)
	}
}

func validUntil(info mediaInfo, now time.Time) time.Time {
	end := now.Add(3 * time.Minute)
	for _, f := range append([]mediaInfo{info}, info.Formats...) {
		if f.URL == "" {
			continue
		}
		u, e := url.Parse(f.URL)
		if e != nil {
			return now
		}
		q := u.Query()
		for _, param := range []string{"expire", "expires", "Expires"} {
			for _, v := range q[param] {
				n, e := strconv.ParseInt(v, 10, 64)
				if e != nil {
					return now
				}
				if d := time.Unix(n, 0).Add(-30 * time.Second); d.Before(end) {
					end = d
				}
			}
		}
	}
	return end
}

// Re-decode each hit so callers never share mutable maps or slices.
// A canceled leader releases waiters to elect a replacement.
func (r *Runner) Extract(ctx context.Context, page string, cfg config.Config) (mediaInfo, error) {
	if r == nil {
		return mediaInfo{}, r.available()
	}
	k := keyFor(page, cfg)
	c := &r.cache
	var flight *lookupFlight
	for os.Getenv("SOCIALSAVE_NO_EXTRACT_CACHE") != "1" {
		if ctx.Err() != nil {
			return mediaInfo{}, errs.PlatformUnavailable("")
		}
		if s := c.lookup(k); s != nil {
			info, err := decodeInfo(s.data)
			if err != nil {
				return mediaInfo{}, err
			}
			return unwrapInfo(info)
		}
		c.Lock()
		if c.entries[k] != nil {
			c.Unlock()
			continue
		}
		if active := c.pending[k]; active != nil {
			c.Unlock()
			select {
			case <-ctx.Done():
				return mediaInfo{}, errs.PlatformUnavailable("")
			case <-active.done:
				if ctx.Err() == nil && active.failure != nil {
					copyErr := *active.failure
					return mediaInfo{}, &copyErr
				}
				continue
			}
		}
		if c.pending == nil {
			c.pending = make(map[extractKey]*lookupFlight)
			c.entries = make(map[extractKey]*snapshot)
		}
		flight = &lookupFlight{done: make(chan struct{})}
		c.pending[k] = flight
		c.Unlock()
		defer func() { c.Lock(); delete(c.pending, k); close(flight.done); c.Unlock() }()
		break
	}
	var raw string
	info, err := r.extract(ctx, page, cfg, &raw)
	if failure, ok := err.(*errs.Error); ok && failure != nil && flight != nil && ctx.Err() == nil && cfg.LocalEngine && batchShort.MatchString(page) {
		copyErr := *failure
		flight.failure = &copyErr
	}
	if err == nil && ctx.Err() == nil && len(raw) <= maxSnapshotBytes && os.Getenv("SOCIALSAVE_NO_EXTRACT_CACHE") != "1" {
		now := time.Now()
		end := validUntil(info, now)
		c.Lock()
		if c.entries != nil && end.After(now) {
			for key, s := range c.entries {
				if !now.Before(s.until) {
					delete(c.entries, key)
				}
			}
			total := len(raw)
			for _, s := range c.entries {
				total += len(s.data)
			}
			for len(c.entries) >= maxSnapshots || total > maxCacheBytes {
				var oldest extractKey
				var first time.Time
				for key, s := range c.entries {
					if first.IsZero() || s.until.Before(first) {
						oldest, first = key, s.until
					}
				}
				total -= len(c.entries[oldest].data)
				delete(c.entries, oldest)
			}
			c.entries[k] = &snapshot{raw, end}
		}
		c.Unlock()
	}
	return info, err
}

func (r *Runner) replay(k extractKey) *snapshot {
	if !k.local || !hostMatches(hostOf(k.page), "youtube.com", "youtu.be", "youtube-nocookie.com") {
		return nil
	}
	s := r.cache.lookup(k)
	if s == nil {
		return nil
	}
	info, err := decodeInfo(s.data)
	if err != nil || info.ExtractorKey != "Youtube" || info.Live || (info.Type != "" && info.Type != "video") || len(info.Formats) == 0 {
		return nil
	}
	return s
}
