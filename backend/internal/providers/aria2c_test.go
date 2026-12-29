package providers

import (
	"os"
	"path/filepath"
	"runtime"
	"testing"
)

func TestAria2cArgsEmptyWhenMissing(t *testing.T) {
	resetAria2cForTest()
	t.Setenv("ARIA2C_PATH", filepath.Join(t.TempDir(), "missing-aria2c"))
	t.Setenv("YTDLP_PATH", filepath.Join(t.TempDir(), "yt-dlp"))
	t.Setenv("PATH", t.TempDir())
	if runtime.GOOS == "windows" {
		t.Setenv("LOCALAPPDATA", t.TempDir())
	}
	if got := aria2cArgs(); len(got) != 0 {
		t.Fatalf("expected no aria2c flags, got %v", got)
	}
}

func TestAria2cArgsWhenPresent(t *testing.T) {
	resetAria2cForTest()
	dir := t.TempDir()
	name := "aria2c"
	if runtime.GOOS == "windows" {
		name = "aria2c.exe"
	}
	bin := filepath.Join(dir, name)
	if err := os.WriteFile(bin, []byte("fake"), 0o755); err != nil {
		t.Fatal(err)
	}
	t.Setenv("ARIA2C_PATH", bin)
	got := aria2cArgs()
	if len(got) < 4 || got[0] != "--downloader" || got[1] != "aria2c" {
		t.Fatalf("aria2c flags: %v", got)
	}
	found := false
	for i := 0; i < len(got)-1; i++ {
		if got[i] == "--downloader-args" && got[i+1] != "" {
			found = true
		}
	}
	if !found {
		t.Fatalf("missing downloader args: %v", got)
	}
}

func TestDownloadArgsKeepNativeFallback(t *testing.T) {
	resetAria2cForTest()
	t.Setenv("ARIA2C_PATH", filepath.Join(t.TempDir(), "missing-aria2c"))
	t.Setenv("YTDLP_PATH", filepath.Join(t.TempDir(), "yt-dlp"))
	t.Setenv("PATH", t.TempDir())
	args := downloadArgs("https://example.com/v", testSettings("youtube"), "best", "out.mp4", "", "original")
	for _, a := range args {
		if a == "aria2c" {
			t.Fatalf("native path should not mention aria2c: %v", args)
		}
	}
	foundN := false
	for i := 0; i < len(args)-1; i++ {
		if args[i] == "--concurrent-fragments" && args[i+1] == "16" {
			foundN = true
		}
	}
	if !foundN {
		t.Fatalf("expected concurrent fragments: %v", args)
	}
}
