package providers

import (
	"bytes"
	"context"
	"errors"
	"io"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
)

type batchSink struct {
	bytes.Buffer
	closed bool
}

func (b *batchSink) Close() error { b.closed = true; return nil }

func TestStandbySingleConsumer(t *testing.T) {
	var s startSlot
	sink := &batchSink{}
	p := &standby{args: []string{"--print", shortInfoTemplate}, in: sink}
	s.next.Store(p)
	for _, page := range []string{"https://youtube.com.example.org/shorts/abcdefghijk", "http://youtube.com/shorts/abcdefghijk", shortPage + "?x=1\nhttps://example.org", shortPage + "?x=1\r--version", shortPage + "?x=☃"} {
		if s.claim([]string{"--print", shortInfoTemplate, "--", page}) != nil {
			t.Fatal("invalid batch input", page)
		}
	}
	if s.claim([]string{"--print", "other", "--", shortPage}) != nil {
		t.Fatal("shared across settings")
	}
	var wg sync.WaitGroup
	var claims atomic.Int32
	for i := 0; i < 16; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			if s.claim([]string{"--print", shortInfoTemplate, "--", shortPage + "?si=abc"}) == p {
				claims.Add(1)
			}
		}()
	}
	wg.Wait()
	s.expire(p)
	if claims.Load() != 1 || sink.closed {
		t.Fatal("timer interfered with claimed process")
	}
	s.next.Store(p)
	s.expire(p)
	if s.next.Load() != nil || !sink.closed || sink.Len() != 0 {
		t.Fatal("idle process was sent input or retained")
	}
}

func TestStandbySubmission(t *testing.T) {
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	sink := &batchSink{}
	p := &standby{in: sink, done: make(chan struct{}), cancel: cancel, err: errors.New("refused")}
	p.diagnostics.WriteString("Private video")
	close(p.done)
	_, diag, err, used := p.submit(ctx, shortPage)
	if !used || err != p.err || diag != "Private video" || !sink.closed || sink.String() != shortPage+"\n" {
		t.Fatal("lost extractor result or repeated request")
	}
	cancel()
	sink.Reset()
	if _, _, err, used = p.submit(ctx, shortPage); !used || !errors.Is(err, context.Canceled) || sink.Len() != 0 {
		t.Fatal("sent canceled URL")
	}
}

func TestStandbyBrokenPipe(t *testing.T) {
	reader, writer := io.Pipe()
	reader.Close()
	p := &standby{in: writer, done: make(chan struct{}), cancel: func() {}}
	close(p.done)
	if _, _, _, used := p.submit(context.Background(), shortPage); used {
		t.Fatal("unaccepted URL needs normal extraction")
	}
}

func TestDecodeShortOnce(t *testing.T) {
	info, ok := decodeShortOutput(fixtureJSON)
	if !ok || len(info.Formats) != 1 || info.Formats[0].HTTPHeaders["A"] != "one" {
		t.Fatal("lost stream data")
	}
	for _, raw := range []string{"NA", strings.Replace(fixtureJSON, "abcdefghijk", "", 1), `{"id":"x","formats":[]}`, `{"id":"x","formats":null}`} {
		if _, ok := decodeShortOutput(raw); ok {
			t.Fatal("accepted invalid metadata")
		}
	}
}
