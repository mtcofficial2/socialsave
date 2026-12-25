package providers

import (
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"sync"
)

var (
	ariaOnce sync.Once
	ariaPath string
)

// aria2cPath finds an optional aria2c binary. Missing aria2c is normal:
// Android and the Windows bundle do not ship it, and yt-dlp's native
// downloader stays in use.
func aria2cPath() string {
	ariaOnce.Do(func() {
		if path := envFile("ARIA2C_PATH"); path != "" {
			ariaPath = path
			return
		}
		if path, err := exec.LookPath("aria2c"); err == nil {
			ariaPath = path
			return
		}
		var candidates []string
		if local := os.Getenv("LOCALAPPDATA"); local != "" {
			candidates = append(candidates, filepath.Join(local, "SocialSave", "aria2c.exe"))
		}
		if exe, err := os.Executable(); err == nil {
			dir := filepath.Dir(exe)
			candidates = append(candidates, filepath.Join(dir, "aria2c.exe"), filepath.Join(dir, "aria2c"))
		}
		if ytdlp := findYTDLP(); ytdlp != "" {
			dir := filepath.Dir(ytdlp)
			candidates = append(candidates, filepath.Join(dir, "aria2c.exe"), filepath.Join(dir, "aria2c"))
		}
		for _, candidate := range candidates {
			info, err := os.Stat(candidate)
			if err == nil && !info.IsDir() {
				ariaPath = candidate
				return
			}
		}
	})
	return ariaPath
}

// aria2cArgs returns yt-dlp flags that hand HTTP downloads to aria2c.
// Empty when aria2c is not installed.
func aria2cArgs() []string {
	path := aria2cPath()
	if path == "" {
		return nil
	}
	args := []string{"--downloader", "aria2c"}
	if dir := filepath.Dir(path); dir != "." && dir != "" {
		args = append(args, "--downloader-location", dir)
	}
	// 16 connections, 1 MiB pieces, no fallocate delay. Native HLS/DASH
	// fragment downloads stay on yt-dlp via --concurrent-fragments.
	args = append(args, "--downloader-args", "aria2c:-x16 -s16 -k1M -j16 --file-allocation=none --summary-interval=0 --max-tries=3")
	return args
}

func resetAria2cForTest() {
	ariaOnce = sync.Once{}
	ariaPath = ""
}

func aria2cEnabled() bool {
	return strings.TrimSpace(aria2cPath()) != ""
}
