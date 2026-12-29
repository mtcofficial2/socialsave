package server

import (
	"compress/gzip"
	"context"
	"encoding/json"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"
)

// Package tests save at once so they can read storage right after a change.
func init() {
	chatBlobDelay = 0
	chatEphemeralDelay = 0
}

type countingBlob struct {
	mu   sync.Mutex
	puts int
	last []byte
}

func (b *countingBlob) PutBytes(_ context.Context, _ string, body []byte) error {
	b.mu.Lock()
	defer b.mu.Unlock()
	b.puts++
	b.last = append([]byte(nil), body...)
	return nil
}

func (b *countingBlob) GetBytes(_ context.Context, _ string) ([]byte, error) {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.last, nil
}

func (b *countingBlob) count() int {
	b.mu.Lock()
	defer b.mu.Unlock()
	return b.puts
}

func TestChatStoreUploadsAreBatchedAndFlushed(t *testing.T) {
	old := chatBlobDelay
	chatBlobDelay = 150 * time.Millisecond
	defer func() { chatBlobDelay = old }()
	blob := &countingBlob{}
	room := &chatRoom{blob: blob, file: t.TempDir() + "/chat.json", seenSaved: map[string]int64{}}
	room.data.Users = []chatUser{{ID: "u1", Username: "ann"}}
	for i := 0; i < 20; i++ {
		room.mu.Lock()
		room.data.Users[0].LastSeen = int64(i + 1)
		room.mu.Unlock()
		room.persist(context.Background())
	}
	if got := blob.count(); got != 0 {
		t.Fatalf("uploaded %d times before the batch window ended", got)
	}
	time.Sleep(400 * time.Millisecond)
	if got := blob.count(); got != 1 {
		t.Fatalf("want one batched upload, got %d", got)
	}
	// Nothing changed, so a new save sends nothing.
	room.persist(context.Background())
	time.Sleep(400 * time.Millisecond)
	if got := blob.count(); got != 1 {
		t.Fatalf("an unchanged store was uploaded again (%d)", got)
	}
	// A change waiting in the batch is sent when the server stops.
	room.mu.Lock()
	room.data.Users[0].LastSeen = 99
	room.mu.Unlock()
	room.persist(context.Background())
	room.flushStore(context.Background())
	if got := blob.count(); got != 2 {
		t.Fatalf("flush on stop did not upload the waiting change (%d)", got)
	}
	if decodeChat(blob.last).Users[0].LastSeen != 99 {
		t.Fatal("flushed copy is not the newest")
	}
}

func TestEphemeralPresenceAndReceiptsDoNotUploadAtOnce(t *testing.T) {
	oldBlob, oldEph := chatBlobDelay, chatEphemeralDelay
	chatBlobDelay = 80 * time.Millisecond
	chatEphemeralDelay = 400 * time.Millisecond
	defer func() {
		chatBlobDelay = oldBlob
		chatEphemeralDelay = oldEph
	}()
	blob := &countingBlob{}
	room := &chatRoom{blob: blob, file: t.TempDir() + "/chat.json", seenSaved: map[string]int64{}}
	room.data.Users = []chatUser{{ID: "u1", Username: "ann", LastSeen: 1}}
	room.data.Threads = []chatThread{{
		ID: "t1", A: "u1", B: "u2", Next: 2,
		Messages: []chatMessage{{ID: 1, From: "u2", Text: "hi", Status: "sent"}},
		Seen:     map[string]chatSeen{"u1": {Delivered: 0, Read: 0}},
	}}

	room.mu.Lock()
	room.data.Users[0].LastSeen = 2
	room.data.Threads[0].Seen["u1"] = chatSeen{Delivered: 1, Read: 1}
	room.mu.Unlock()
	room.persistEphemeral(context.Background())
	time.Sleep(180 * time.Millisecond)
	if got := blob.count(); got != 0 {
		t.Fatalf("presence/receipt change uploaded too soon (%d)", got)
	}

	room.mu.Lock()
	room.data.Threads[0].Messages = append(room.data.Threads[0].Messages, chatMessage{ID: 2, From: "u1", Text: "hello"})
	room.data.Threads[0].Next = 3
	room.mu.Unlock()
	room.persist(context.Background())
	time.Sleep(200 * time.Millisecond)
	if got := blob.count(); got != 1 {
		t.Fatalf("durable message change should upload promptly, got %d", got)
	}
	saved := decodeChat(blob.last)
	if len(saved.Threads) != 1 || len(saved.Threads[0].Messages) != 2 {
		t.Fatal("durable upload missed the new message")
	}
	if saved.Users[0].LastSeen != 2 || saved.Threads[0].Seen["u1"].Read != 1 {
		t.Fatal("durable upload should include the waiting presence and receipts")
	}

	room.mu.Lock()
	room.data.Users[0].LastSeen = 3
	room.mu.Unlock()
	room.persistEphemeral(context.Background())
	room.flushStore(context.Background())
	if got := blob.count(); got != 2 {
		t.Fatalf("shutdown did not flush ephemeral state (%d)", got)
	}
	if decodeChat(blob.last).Users[0].LastSeen != 3 {
		t.Fatal("flushed copy missed the latest last-seen")
	}
}

func TestInboxReceiptsStayInMemoryUntilDurableSave(t *testing.T) {
	oldBlob, oldEph := chatBlobDelay, chatEphemeralDelay
	chatBlobDelay = 80 * time.Millisecond
	chatEphemeralDelay = time.Hour
	defer func() {
		chatBlobDelay = oldBlob
		chatEphemeralDelay = oldEph
	}()

	app := testApp(t)
	app.chat.file = t.TempDir() + "/accounts.json"
	blob := &countingBlob{}
	app.chat.blob = blob
	ada := registerChat(t, app, `{"phone":"256700009001","username":"adaeph"}`)
	ben := registerChat(t, app, `{"phone":"256700009002","username":"beneph"}`)
	opened := postChat(app, "/api/v1/chat/threads", ada.token, `{"username":"beneph"}`)
	var thread struct {
		ID string `json:"id"`
	}
	if err := json.Unmarshal(opened.Body.Bytes(), &thread); err != nil || thread.ID == "" {
		t.Fatalf("open %d %s", opened.Code, opened.Body.String())
	}
	if postChat(app, "/api/v1/chat/threads/"+thread.ID, ada.token, `{"text":"hello"}`).Code != http.StatusOK {
		t.Fatal("post")
	}
	time.Sleep(200 * time.Millisecond)
	before := blob.count()
	if before < 1 {
		t.Fatal("durable chat changes never reached storage")
	}

	if getChat(app, "/api/v1/chat/threads", ben.token).Code != http.StatusOK {
		t.Fatal("inbox")
	}
	if postChat(app, "/api/v1/chat/threads/"+thread.ID+"/read", ben.token, `{"id":1}`).Code != http.StatusOK {
		t.Fatal("read")
	}
	time.Sleep(200 * time.Millisecond)
	if got := blob.count(); got != before {
		t.Fatalf("presence/receipt poll uploaded the store (%d -> %d)", before, got)
	}

	live := getChat(app, "/api/v1/chat/threads/"+thread.ID+"?after=0", ada.token)
	if live.Code != http.StatusOK || !strings.Contains(live.Body.String(), `"status":"read"`) {
		t.Fatalf("live receipt missing %s", live.Body.String())
	}

	if postChat(app, "/api/v1/chat/threads/"+thread.ID, ada.token, `{"text":"again"}`).Code != http.StatusOK {
		t.Fatal("second post")
	}
	time.Sleep(200 * time.Millisecond)
	if got := blob.count(); got <= before {
		t.Fatalf("new message did not upload (%d)", got)
	}
}

func TestJSONResponsesAreGzippedWhenAsked(t *testing.T) {
	request := httptest.NewRequest(http.MethodGet, "/api/v1/platforms", nil)
	request.Header.Set("Accept-Encoding", "gzip")
	response := httptest.NewRecorder()
	testApp(t).Router().ServeHTTP(response, request)
	if response.Header().Get("Content-Encoding") != "gzip" {
		t.Fatalf("want gzip, got %q", response.Header().Get("Content-Encoding"))
	}
	reader, err := gzip.NewReader(response.Body)
	if err != nil {
		t.Fatal(err)
	}
	body, _ := io.ReadAll(reader)
	if !strings.Contains(string(body), `"platforms"`) {
		t.Fatalf("unexpected body %s", body)
	}
	plain := httptest.NewRecorder()
	testApp(t).Router().ServeHTTP(plain, httptest.NewRequest(http.MethodGet, "/api/v1/platforms", nil))
	if plain.Header().Get("Content-Encoding") != "" || !strings.Contains(plain.Body.String(), `"platforms"`) {
		t.Fatal("clients that do not ask for gzip must get plain JSON")
	}
}
