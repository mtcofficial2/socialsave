package providers

import (
	"bytes"
	"context"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"regexp"
	"runtime"
	"slices"
	"sync/atomic"
	"time"
)

// One URL-free process per desktop engine launch. yt-dlp reads its batch
// before extraction. Closing stdin without writing ends the idle process.
type standby struct {
	args             []string
	in               io.WriteCloser
	cancel           context.CancelFunc
	done             chan struct{}
	out, diagnostics bytes.Buffer
	err              error
}

type startSlot struct{ next atomic.Pointer[standby] }

// Only plain ASCII links may enter the line-oriented batch reader. Everything
// else still uses a separate argv element after --, as before.
var batchShort = regexp.MustCompile(`^https://(?:www\.|m\.)?youtube\.com/shorts/[A-Za-z0-9_-]{11}/?(?:[?#][!-~]*)?$`)

// PrimeShort starts the child before the API accepts requests, so even
// an immediate preview can use the same process. Initialization runs in parallel.
func (reg *Registry) PrimeShort(ctx context.Context) {
	r := reg.runner
	if runtime.GOOS != "windows" || !reg.cfg.LocalEngine || !reg.cfg.Enabled("youtube") ||
		os.Getenv("EXIT_WITH_STDIN") != "1" || !filepath.IsAbs(r.bin) || r.bin != envFile("YTDLP_PATH") || ctx.Err() != nil {
		return
	}
	args := extractArgs("https://www.youtube.com/shorts/", reg.cfg)
	child, cancel := context.WithCancel(ctx)
	p := &standby{args: args, cancel: cancel, done: make(chan struct{})}
	cmd := exec.CommandContext(child, r.bin, append(slices.Clone(args), "--batch-file", "-")...)
	hideWindow(cmd)
	cmd.Stdout = &limitedWriter{buf: &p.out, max: 32 << 20}
	cmd.Stderr = &limitedWriter{buf: &p.diagnostics, max: 8000}
	cmd.WaitDelay = 2 * time.Second
	in, err := cmd.StdinPipe()
	if err != nil {
		cancel()
		return
	}
	p.in = in
	if err = cmd.Start(); err != nil {
		in.Close()
		cancel()
		return
	}
	if !r.slot.next.CompareAndSwap(nil, p) {
		in.Close()
	}
	go func() {
		timer := time.AfterFunc(15*time.Second, func() { r.slot.expire(p) })
		p.err = cmd.Wait()
		timer.Stop()
		r.slot.next.CompareAndSwap(p, nil)
		close(p.done)
		cancel()
	}()
}

func (s *startSlot) expire(p *standby) {
	if s.next.CompareAndSwap(p, nil) {
		p.in.Close()
	}
}

func (s *startSlot) claim(args []string) *standby {
	p := s.next.Load()
	if p == nil || len(args) != len(p.args)+2 || args[len(args)-2] != "--" ||
		!slices.Equal(p.args, args[:len(p.args)]) || !batchShort.MatchString(args[len(args)-1]) {
		return nil
	}
	if s.next.CompareAndSwap(p, nil) {
		return p
	}
	return nil
}

// Called under the same extraction semaphore as the regular process.
// Fall back only if the idle process never accepted the URL.
func (p *standby) submit(ctx context.Context, page string) (string, string, error, bool) {
	if err := ctx.Err(); err != nil {
		p.in.Close()
		return "", "", err, true
	}
	stop := context.AfterFunc(ctx, p.cancel)
	defer stop()
	_, err := io.WriteString(p.in, page+"\n")
	p.in.Close()
	<-p.done
	if ctx.Err() != nil {
		return "", "", ctx.Err(), true
	}
	if err != nil {
		return "", "", nil, false
	}
	return p.out.String(), p.diagnostics.String(), p.err, true
}
