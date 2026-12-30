package providers

import (
	"math"
	"testing"
)

func TestSelectedStreamProgress(t *testing.T) {
	tr := NewProgressTracker(nil)
	tr.Line("SSPLAN|137+140|500|9500|NA")
	tr.Line("SSBYTES|137|500|500|NA|finished")
	if p := tr.Snapshot(); p.Value != 0.05 || p.Downloaded != 500 || p.Total != 10000 {
		t.Fatal(p)
	}
	tr.Line("SSBYTES|140|4500|9500|2048.5|downloading")
	if p := tr.Snapshot(); p.Value != 0.5 || p.Speed != 2048.5 {
		t.Fatal(p)
	}
	tr.Line("SSBYTES|140|9500|9500|NA|finished")
	if p := tr.Snapshot(); p.Value != 0.99 || p.Downloaded != 10000 {
		t.Fatal(p)
	}
	tr.Line("[Merger] Merging formats")
	if p := tr.Snapshot(); !p.Unquantified || p.Phase != "merging" || p.Speed != 0 {
		t.Fatal(p)
	}
}
func TestUnknownAndCorrectedStreamTotals(t *testing.T) {
	tr := NewProgressTracker(nil)
	tr.Line("SSPLAN|v+a|NA|NA|NA")
	tr.Line("SSBYTES|v|400|500|200|downloading")
	if p := tr.Snapshot(); !p.Unquantified || p.Total != 0 || p.Downloaded != 400 {
		t.Fatal(p)
	}
	tr.Line("SSBYTES|v|500|500|NA|finished")
	tr.Line("SSBYTES|a|100|250|10|downloading")
	if p := tr.Snapshot(); math.Abs(p.Value-.8) > 1e-8 {
		t.Fatal(p)
	}
	tr.Line("SSBYTES|a|100|11500|10|downloading")
	if p := tr.Snapshot(); p.Value != .05 || p.Total != 12000 {
		t.Fatal(p)
	}
	tr.Line("SSPLAN|other|NA|NA|200")
	tr.Line("SSBYTES|other|50|NA|NA|downloading")
	if p := tr.Snapshot(); p.Value != .25 || p.Downloaded != 50 {
		t.Fatal(p)
	}
	tr.Line("SSBYTES|other|250|200|NA|downloading")
	if p := tr.Snapshot(); !p.Unquantified || p.Total != 0 {
		t.Fatal(p)
	}
}
func TestNoPlanOrPercentOnly(t *testing.T) {
	tr := NewProgressTracker(nil)
	tr.Line("[download] 96% of ~ 100MiB")
	tr.Line("SSBYTES|137|100|100|NA|finished")
	if p := tr.Snapshot(); !p.Unquantified || p.Value != 0 || p.Downloaded != 100 {
		t.Fatal(p)
	}
}
