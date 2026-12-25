package providers

import "testing"

func TestProgressTrackerMergedIsMonotonic(t *testing.T) {
	var seen []Progress
	tr := NewProgressTracker(func(p Progress) { seen = append(seen, p) })
	lines := []string{
		"[youtube] YE7VzlLtp-4: Downloading webpage",
		"[info] YE7VzlLtp-4: Downloading 1 format(s): 137+140",
		"[download] Destination: Big Buck Bunny.f137.mp4",
		"[download]   0.0% of   90.00MiB at  Unknown B/s ETA Unknown",
		"[download]  50.0% of   90.00MiB at    2.00MiB/s ETA 00:22",
		"[download] 100.0% of   90.00MiB at    2.00MiB/s ETA 00:00",
		"[download] 100% of   90.00MiB in 00:00:45 at 2.00MiB/s",
		"[download] Destination: Big Buck Bunny.f140.m4a",
		"[download]   1.0% of    9.00MiB at  500.00KiB/s ETA 00:18",
		"[download] 100% of    9.00MiB in 00:00:04 at 2.10MiB/s",
		"[Merger] Merging formats into \"Big Buck Bunny.mp4\"",
		"Deleting original file Big Buck Bunny.f137.mp4",
	}
	for _, l := range lines {
		tr.Line(l)
	}
	prev := -1.0
	for _, p := range seen {
		if p.Value < prev {
			t.Fatalf("went backwards: %v after %v", p.Value, prev)
		}
		prev = p.Value
	}
	last := tr.Snapshot()
	if last.Phase != "merging" || !last.Unquantified || last.Value < 0.90 || last.Value > 0.99 {
		t.Fatalf("merge step: %+v", last)
	}
	if last.Total != 99*(1<<20) {
		t.Fatalf("total %d", last.Total)
	}
	mid := seen[1]
	if mid.Value < 0.42 || mid.Value > 0.46 || mid.Speed != 2*(1<<20) {
		t.Fatalf("video half: %+v", mid)
	}
	audio := seen[4]
	if audio.Value < 0.86 {
		t.Fatalf("audio start went back: %+v", audio)
	}
}

func TestProgressTrackerSingleStream(t *testing.T) {
	tr := NewProgressTracker(nil)
	tr.Line("[info] 76790: Downloading 1 format(s): bytevc1_720p_1")
	tr.Line("[download] Destination: TikTok.mp4")
	tr.Line("[download]  25.0% of ~   6.60MiB at    1.20MiB/s ETA 00:05 (frag 2/8)")
	if v := tr.Snapshot().Value; v < 0.23 || v > 0.25 {
		t.Fatalf("single 25%%: %v", v)
	}
}

func TestProgressTrackerUsesRealStreamSizes(t *testing.T) {
	tr := NewProgressTracker(nil)
	tr.Line("[info] x: Downloading 1 format(s): 137+140")
	tr.Line("[download] Destination: v.mp4")
	tr.Line("[download] 100.0% of   90.00MiB at    2.00MiB/s ETA 00:00")
	tr.Line("[download] Destination: a.m4a")
	tr.Line("[download]  50.0% of    9.00MiB at    1.00MiB/s ETA 00:04")
	got := tr.Snapshot()
	// 90 + 4.5 of 99 MiB, mapped onto the 0.96 download share.
	want := (94.5 / 99.0) * 0.96
	if got.Value < want-0.02 || got.Value > want+0.02 {
		t.Fatalf("byte-weighted value %v want ~%v", got.Value, want)
	}
	if got.Downloaded < 94*(1<<20) || got.Total != 99*(1<<20) {
		t.Fatalf("bytes %+v", got)
	}
}

func TestProgressTrackerExpectedTotalAndUnknownSize(t *testing.T) {
	tr := NewProgressTracker(nil)
	tr.SetExpectedTotal(100 << 20)
	tr.Line("[download] Destination: clip.mp4")
	tr.Line("[download]  40.0% of ~  50.00MiB at    1.00MiB/s ETA 00:30")
	got := tr.Snapshot()
	want := (20.0 / 100.0) * 0.96
	if got.Value < want-0.02 || got.Value > want+0.02 {
		t.Fatalf("seeded total value %v want ~%v", got.Value, want)
	}

	unknown := NewProgressTracker(nil)
	unknown.Line("[download] Destination: live.mp4")
	unknown.Line("[download]  10.0%")
	snap := unknown.Snapshot()
	if snap.Unquantified && snap.Value != 0 {
		t.Fatalf("percent-only should still move: %+v", snap)
	}
	if snap.Value <= 0 {
		t.Fatalf("percent-only stayed at 0: %+v", snap)
	}
}

func TestProgressTrackerMergeIsUnquantified(t *testing.T) {
	tr := NewProgressTracker(nil)
	tr.Line("[download] Destination: clip.mp4")
	tr.Line("[download] 100.0% of   10.00MiB at    2.00MiB/s ETA 00:00")
	before := tr.Snapshot().Value
	tr.Line("[Merger] Merging formats into \"clip.mp4\"")
	tr.Line("[ffmpeg] Merging formats into \"clip.mp4\"")
	got := tr.Snapshot()
	if got.Phase != "merging" || !got.Unquantified {
		t.Fatalf("merge flags: %+v", got)
	}
	if got.Value < before {
		t.Fatalf("merge went backwards: %v -> %v", before, got.Value)
	}
	if got.Value >= 0.97 && before < 0.97 {
		t.Fatalf("merge invented a jump to %v from %v", got.Value, before)
	}
}
