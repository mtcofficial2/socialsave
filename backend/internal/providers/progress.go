package providers

import (
	"math"
	"strconv"
	"strings"
	"sync"
)

// Total is zero until the size of every selected stream is known.
// Only a completed job may report 100%.
type Progress struct {
	Value             float64
	Downloaded, Total int64
	Speed             float64
	Phase             string
	Unquantified      bool
}

type streamBytes struct{ received, total int64 }
type ProgressTracker struct {
	mu      sync.Mutex
	streams map[string]streamBytes
	last    Progress
	report  func(Progress)
}

func NewProgressTracker(report func(Progress)) *ProgressTracker {
	return &ProgressTracker{report: report, last: Progress{Phase: "downloading", Unquantified: true}}
}

func byteCount(s string) int64 {
	n, err := strconv.ParseInt(s, 10, 64)
	if err != nil || n < 0 {
		return 0
	}
	return n
}

// before_dl supplies the actual selection, which may differ from preview.
// A second plan is a new attempt, not more bytes for the previous file.
func (t *ProgressTracker) Line(line string) {
	line = strings.TrimSpace(line)
	t.mu.Lock()
	defer t.mu.Unlock()
	p := t.last
	fields := strings.Split(line, "|")
	switch {
	case len(fields) == 5 && fields[0] == "SSPLAN":
		ids := strings.Split(fields[1], "+")
		t.streams = make(map[string]streamBytes)
		for i, id := range ids {
			var total int64
			if len(ids) == 1 {
				total = byteCount(fields[4])
			} else if i < 2 {
				total = byteCount(fields[i+2])
			}
			t.streams[id] = streamBytes{total: total}
		}
		p = Progress{Phase: "downloading", Unquantified: true}
	case len(fields) == 6 && fields[0] == "SSBYTES":
		id := fields[1]
		if t.streams == nil {
			t.streams = map[string]streamBytes{"": {}}
		}
		part := t.streams[id]
		part.received = byteCount(fields[2])
		if total := byteCount(fields[3]); total > 0 {
			part.total = total
		}
		if fields[5] == "finished" && part.received > 0 {
			part.total = part.received
		}
		t.streams[id] = part
		p = Progress{Phase: "downloading"}
		if speed, err := strconv.ParseFloat(fields[4], 64); err == nil && speed > 0 && !math.IsInf(speed, 0) && fields[5] != "finished" {
			p.Speed = speed
		}
		for _, v := range t.streams {
			p.Downloaded += v.received
			if v.total <= 0 || v.received > v.total {
				p.Unquantified = true
			}
			p.Total += v.total
		}
		if p.Unquantified || p.Total <= 0 {
			p.Total = 0
			p.Unquantified = true
		} else {
			p.Value = min(0.99, float64(p.Downloaded)/float64(p.Total))
		}
	case strings.HasPrefix(line, "[Merger]"), strings.HasPrefix(line, "[VideoRemuxer]"), strings.HasPrefix(line, "[ExtractAudio]"), strings.HasPrefix(line, "[VideoConvertor]"), strings.HasPrefix(line, "[Fixup"), strings.HasPrefix(line, "[ffmpeg]"):
		p.Phase = "merging"
		p.Speed = 0
		p.Unquantified = true
	default:
		return
	}
	t.last = p
	if t.report != nil {
		t.report(p)
	}
}
func (t *ProgressTracker) Snapshot() Progress { t.mu.Lock(); defer t.mu.Unlock(); return t.last }
