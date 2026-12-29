package providers

import (
	"regexp"
	"strconv"
	"strings"
	"sync"
)

// Progress is one smooth, never-decreasing view of a yt-dlp save.
//
// yt-dlp reports each stream on its own: a merged 1080p save goes 0-100% for
// the video, starts again at 0% for the audio, then sits silent while ffmpeg
// merges. The app showed that as an empty or jumping bar. ProgressTracker
// folds the streams and the merge into one 0..0.99 value with real bytes and
// speed. Stream shares follow the sizes yt-dlp reports. Merge has no reliable
// percentage, so Phase is "merging" and Unquantified is set.
type Progress struct {
	Value        float64 // 0..0.99 until the file is ready
	Downloaded   int64   // bytes received so far, all streams
	Total        int64   // bytes expected for the streams seen so far (0 = unknown)
	Speed        float64 // bytes per second (0 = unknown)
	Phase        string  // "downloading" or "merging"
	Unquantified bool    // true when a real percentage cannot be computed
}

// ProgressTracker parses yt-dlp's default "--newline --progress" output.
type ProgressTracker struct {
	mu            sync.Mutex
	streams       int     // expected streams ("137+140" = 2)
	index         int     // current stream, -1 before the first
	pct           float64 // current stream 0..1
	curTotal      int64   // current stream size
	doneBytes     int64   // finished streams
	expectedTotal int64   // analyze metadata size, 0 if unknown
	totals        []int64 // per-stream sizes as they become known
	last          Progress
	report        func(Progress)
}

func NewProgressTracker(report func(Progress)) *ProgressTracker {
	return &ProgressTracker{streams: 1, index: -1, report: report, last: Progress{Phase: "downloading"}}
}

// SetExpectedTotal seeds the overall size from analyze metadata when it is reliable.
func (t *ProgressTracker) SetExpectedTotal(n int64) {
	if n <= 0 {
		return
	}
	t.mu.Lock()
	t.expectedTotal = n
	t.mu.Unlock()
}

var (
	formatsLine = regexp.MustCompile(`Downloading \d+ format\(s\): (\S+)`)
	percentLine = regexp.MustCompile(`^\[download\]\s+([0-9.]+)% of\s+~?\s*([0-9.]+)\s*([KMGT]i?B|B)(?:.*? at\s+([0-9.]+)\s*([KMGT]i?B|B)/s)?`)
	percentOnly = regexp.MustCompile(`^\[download\]\s+([0-9.]+)%`)
	postLine    = regexp.MustCompile(`^\[(Merger|ExtractAudio|VideoRemuxer|VideoConvertor|Fixup[A-Za-z0-9]*|ffmpeg)\]`)
)

func unitBytes(number, unit string) int64 {
	value, err := strconv.ParseFloat(number, 64)
	if err != nil {
		return 0
	}
	mult := 1.0
	switch strings.TrimSuffix(strings.TrimSuffix(unit, "B"), "i") {
	case "K":
		mult = 1 << 10
	case "M":
		mult = 1 << 20
	case "G":
		mult = 1 << 30
	case "T":
		mult = 1 << 40
	}
	return int64(value * mult)
}

func (t *ProgressTracker) ensureTotals() {
	for len(t.totals) < t.streams {
		t.totals = append(t.totals, 0)
	}
	if t.index >= 0 {
		for len(t.totals) <= t.index {
			t.totals = append(t.totals, 0)
		}
	}
}

// downloadShare is the 0..0.96 portion of the bar used while streams download.
// Merge keeps the last download value; the UI treats merge as unquantified.
func (t *ProgressTracker) downloadShare() (value float64, quantified bool) {
	n := t.streams
	if n < 1 {
		n = 1
	}
	idx := t.index
	if idx < 0 {
		return 0, false
	}
	t.ensureTotals()
	if idx < len(t.totals) && t.curTotal > 0 {
		t.totals[idx] = t.curTotal
	}

	sizes := make([]int64, n)
	var knownSum int64
	knownN := 0
	unknown := 0
	for i := 0; i < n; i++ {
		sz := int64(0)
		if i < len(t.totals) {
			sz = t.totals[i]
		}
		sizes[i] = sz
		if sz > 0 {
			knownSum += sz
			knownN++
		} else {
			unknown++
		}
	}

	downloaded := t.doneBytes
	if t.curTotal > 0 {
		downloaded += int64(t.pct * float64(t.curTotal))
	} else if t.pct > 0 && idx < n && sizes[idx] > 0 {
		downloaded += int64(t.pct * float64(sizes[idx]))
	}

	estimated := knownSum
	if unknown > 0 && knownN > 0 {
		avg := knownSum / int64(knownN)
		if n == 2 && sizes[0] > 0 && sizes[1] <= 0 {
			// Audio is usually much smaller than video. Hold a 10% reserve
			// until the second stream reports its real size.
			estimated = sizes[0] + sizes[0]/10
		} else {
			estimated = knownSum + avg*int64(unknown)
		}
	}
	if t.expectedTotal > estimated {
		estimated = t.expectedTotal
	}

	if estimated > 0 && (downloaded > 0 || t.pct > 0) {
		if downloaded <= 0 && t.curTotal <= 0 {
			return clampF((float64(idx)+t.pct)/float64(n)*0.96, 0, 0.96), true
		}
		return clampF(float64(downloaded)/float64(estimated)*0.96, 0, 0.96), true
	}

	if t.pct > 0 {
		return clampF((float64(idx)+t.pct)/float64(n)*0.96, 0, 0.96), true
	}
	return 0, false
}

// Line feeds one output line; returns true when the view changed.
func (t *ProgressTracker) Line(line string) {
	line = strings.TrimSpace(line)
	if line == "" {
		return
	}
	t.mu.Lock()
	next := t.last
	changed := false
	switch {
	case formatsLine.MatchString(line):
		ids := formatsLine.FindStringSubmatch(line)[1]
		t.streams = strings.Count(ids, "+") + 1
		t.ensureTotals()
	case strings.HasPrefix(line, "[download] Destination:"):
		if t.index >= 0 {
			if t.curTotal > 0 {
				t.doneBytes += t.curTotal
			} else if t.index < len(t.totals) && t.totals[t.index] > 0 {
				t.doneBytes += t.totals[t.index]
			}
		}
		t.index++
		if t.index >= t.streams {
			t.streams = t.index + 1
		}
		t.pct, t.curTotal = 0, 0
		t.ensureTotals()
	case strings.HasPrefix(line, "[download]") && strings.Contains(line, "has already been downloaded"):
		t.pct = 1
		share, quantified := t.downloadShare()
		next.Value = maxF(next.Value, share)
		next.Unquantified = !quantified
		changed = true
	case percentLine.MatchString(line):
		m := percentLine.FindStringSubmatch(line)
		pct, _ := strconv.ParseFloat(m[1], 64)
		if t.index < 0 {
			t.index = 0
		}
		t.pct = clampF(pct/100, 0, 1)
		if total := unitBytes(m[2], m[3]); total > 0 {
			t.curTotal = total
		}
		if m[4] != "" {
			next.Speed = float64(unitBytes(m[4], m[5]))
		}
		share, quantified := t.downloadShare()
		next.Value = maxF(next.Value, share)
		next.Downloaded = maxI(next.Downloaded, t.doneBytes+int64(t.pct*float64(t.curTotal)))
		next.Total = maxI(next.Total, t.doneBytes+t.curTotal)
		if t.expectedTotal > next.Total {
			next.Total = t.expectedTotal
		}
		next.Phase = "downloading"
		next.Unquantified = !quantified
		changed = true
	case percentOnly.MatchString(line) && strings.Contains(line, "[download]"):
		m := percentOnly.FindStringSubmatch(line)
		pct, _ := strconv.ParseFloat(m[1], 64)
		if t.index < 0 {
			t.index = 0
		}
		t.pct = clampF(pct/100, 0, 1)
		share, quantified := t.downloadShare()
		next.Value = maxF(next.Value, share)
		next.Phase = "downloading"
		next.Unquantified = !quantified && t.curTotal <= 0
		changed = true
	case postLine.MatchString(line):
		if next.Phase != "merging" {
			next.Phase = "merging"
			share, _ := t.downloadShare()
			next.Value = maxF(next.Value, share)
		}
		next.Speed = 0
		next.Unquantified = true
		if next.Total > 0 {
			next.Downloaded = next.Total
		}
		changed = true
	}
	next.Value = minF(next.Value, 0.99)
	if changed {
		t.last = next
	}
	report := t.report
	t.mu.Unlock()
	if changed && report != nil {
		report(next)
	}
}

// Snapshot is the latest view.
func (t *ProgressTracker) Snapshot() Progress {
	t.mu.Lock()
	defer t.mu.Unlock()
	return t.last
}

func clampF(v, lo, hi float64) float64 { return maxF(lo, minF(v, hi)) }
func maxF(a, b float64) float64 {
	if a > b {
		return a
	}
	return b
}
func minF(a, b float64) float64 {
	if a < b {
		return a
	}
	return b
}
func maxI(a, b int64) int64 {
	if a > b {
		return a
	}
	return b
}
