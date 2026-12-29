package server

import (
	"bytes"
	"context"
	"crypto/rand"
	"crypto/sha256"
	"crypto/subtle"
	"encoding/hex"
	"encoding/json"
	"errors"
	"io"
	"log/slog"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"
	"unicode/utf8"

	"github.com/go-chi/chi/v5"

	"github.com/aviation256444-boop/socialsave/backend/internal/errs"
	"github.com/aviation256444-boop/socialsave/backend/internal/models"
	"github.com/aviation256444-boop/socialsave/backend/internal/storage"
)

const (
	chatKeep        = 200
	chatRemovedKeep = 200
	chatTextMax     = 400
	chatPostRate    = 20
	chatJoinRate    = 8
	chatPhotoMax    = 512 * 1024
	chatVoiceMax    = 900 * 1024
	chatSongMax     = 16 * 1024 * 1024
	chatFileMax     = 8 * 1024 * 1024
	chatClipMax     = 12 * 1024 * 1024
	chatListPinMax  = 20
	chatSearchMax   = 30
	chatOnlineFor   = 35 * time.Second
	// Last seen lives in memory; it is only written down now and then so a
	// restart keeps a close time. Writing it every few seconds re-sent the
	// whole chat store and used most of the server's bandwidth.
	chatSeenPersist = 30 * time.Minute
	chatEditFor     = 24 * time.Hour
	chatPinMax      = 3
	chatSessionKeep = 2
	chatSchema      = 3
	chatKey         = "chat/accounts.json"
	chatTokenHeader = "X-Chat-Token"
)

// chatBlob is optional durable storage. The Render disk is wiped when the
// service sleeps, so accounts and chats are also written to object storage.
type chatBlob interface {
	PutBytes(ctx context.Context, key string, body []byte) error
	GetBytes(ctx context.Context, key string) ([]byte, error)
}

type chatUser struct {
	ID           string            `json:"id"`
	Phone        string            `json:"phone,omitempty"`
	Email        string            `json:"email,omitempty"`
	Username     string            `json:"username"`
	TokenHash    string            `json:"tokenHash"`
	Sessions     []string          `json:"sessions,omitempty"`
	PasswordHash string            `json:"passwordHash,omitempty"`
	Saved        map[string]string `json:"saved,omitempty"`
	Blocked      []string          `json:"blocked,omitempty"`
	Created      int64             `json:"created"`
	PhotoRev     int64             `json:"photoRev,omitempty"`
	LastSeen     int64             `json:"lastSeen,omitempty"`
	Privacy      chatPrivacy       `json:"privacy,omitempty"`
	RecoveryHash string            `json:"recoveryHash,omitempty"`
	// Disabled is set from Monitor. The account can still sign in and read.
	// Sends, calls, status posts, and scheduled sends are refused.
	Disabled bool         `json:"disabled,omitempty"`
	Stars    []chatStar   `json:"stars,omitempty"`
	Labels   []chatLabel  `json:"labels,omitempty"`
	Devices  []chatDevice `json:"devices,omitempty"`
	// Pins are conversation ids this person keeps at the top of their list.
	// They are not message ids. Message pins stay on the thread.
	Pins []string `json:"pins,omitempty"`
	// UnreadMarks forces a badge without moving the read cursor backwards.
	UnreadMarks []string `json:"unreadMarks,omitempty"`
	// Role is a staff role given by the owner: admin, moderator or support.
	// Empty for everyone else. The owner account is fixed in code.
	Role string `json:"role,omitempty"`
	// RecoveryPlain is shown once to the person registering. It is never stored.
	RecoveryPlain string `json:"-"`
}

type chatMessage struct {
	ID      int64    `json:"id"`
	From    string   `json:"from"`
	Name    string   `json:"name"`
	Text    string   `json:"text"`
	Links   []string `json:"links,omitempty"`
	At      int64    `json:"at"`
	Status  string   `json:"status,omitempty"`
	Voice   string   `json:"voice,omitempty"`
	VoiceMs int      `json:"voiceMs,omitempty"`
	// VoiceLevels is the recorded loudness, one digit 0-9 per bar, so the
	// bubble can draw the real waveform. Empty for older notes.
	VoiceLevels string         `json:"voiceLevels,omitempty"`
	VoiceType   string         `json:"voiceType,omitempty"`
	Reply       int64          `json:"reply,omitempty"`
	ReplyName   string         `json:"replyName,omitempty"`
	ReplyText   string         `json:"replyText,omitempty"`
	Photo       string         `json:"photo,omitempty"`
	PhotoType   string         `json:"photoType,omitempty"`
	Song        string         `json:"song,omitempty"`
	SongName    string         `json:"songName,omitempty"`
	SongMs      int            `json:"songMs,omitempty"`
	SongType    string         `json:"songType,omitempty"`
	EditedAt    int64          `json:"editedAt,omitempty"`
	Touched     int64          `json:"touched,omitempty"`
	Reactions   []chatReaction `json:"reactions,omitempty"`
	Poll        *chatPoll      `json:"poll,omitempty"`
	Card        *chatCard      `json:"card,omitempty"`
	Place       *chatPlace     `json:"place,omitempty"`
	Expires     int64          `json:"expires,omitempty"`
	Call        string         `json:"call,omitempty"`
	CallMs      int            `json:"callMs,omitempty"`
	File        string         `json:"file,omitempty"`
	FileName    string         `json:"fileName,omitempty"`
	FileType    string         `json:"fileType,omitempty"`
	FileSize    int64          `json:"fileSize,omitempty"`
	Clip        bool           `json:"clip,omitempty"`
}

// chatExtra is everything a message carries besides its text. ReplyName and
// ReplyText are a snapshot, so the quote stays after older messages are trimmed.
type chatExtra struct {
	Reply       int64
	ReplyName   string
	ReplyText   string
	Voice       string
	VoiceMs     int
	VoiceLevels string
	VoiceType   string
	Photo       string
	PhotoType   string
	Song        string
	SongName    string
	SongMs      int
	SongType    string
	Poll        *chatPoll
	Card        *chatCard
	Place       *chatPlace
	Call        string
	CallMs      int
	File        string
	FileName    string
	FileType    string
	FileSize    int64
	Clip        bool
}

// chatSeen is how far this person has received or opened the conversation.
// Delivered is two gray ticks. Read is two blue ticks.
type chatSeen struct {
	Delivered   int64 `json:"delivered,omitempty"`
	Read        int64 `json:"read,omitempty"`
	DeliveredAt int64 `json:"deliveredAt,omitempty"`
	ReadAt      int64 `json:"readAt,omitempty"`
}

type chatThread struct {
	ID        string              `json:"id"`
	A         string              `json:"a,omitempty"`
	B         string              `json:"b,omitempty"`
	Title     string              `json:"title,omitempty"`
	Owner     string              `json:"owner,omitempty"`
	Code      string              `json:"code,omitempty"`
	Members   []string            `json:"members,omitempty"`
	Next      int64               `json:"next"`
	Messages  []chatMessage       `json:"messages"`
	Seen      map[string]chatSeen `json:"seen,omitempty"`
	Removed   []int64             `json:"removed,omitempty"`
	Pinned    []int64             `json:"pinned,omitempty"`
	Admins    []string            `json:"admins,omitempty"`
	Announce  bool                `json:"announce,omitempty"`
	About     string              `json:"about,omitempty"`
	Rules     string              `json:"rules,omitempty"`
	InviteExp int64               `json:"inviteExp,omitempty"`
	Vanish    int                 `json:"vanish,omitempty"`
	ClearAt   int64               `json:"clearAt,omitempty"`
	Request   string              `json:"request,omitempty"`
	// Created is when a group was made. Older groups may leave this empty.
	Created int64 `json:"created,omitempty"`
}

// chatInstall is one copy of the app. The id is random and made on that
// device. It is not a hardware serial, and this record has no location.
type chatInstall struct {
	ID           string `json:"id"`
	Platform     string `json:"platform"`
	Version      string `json:"version"`
	Name         string `json:"name,omitempty"`
	Model        string `json:"model,omitempty"`
	Username     string `json:"username,omitempty"`
	First        int64  `json:"first"`
	Seen         int64  `json:"seen"`
	Downloads    int    `json:"downloads,omitempty"`
	LastDownload int64  `json:"lastDownload,omitempty"`
	// SignedIn is true only when this copy opened the app with an account.
	// Username stays as the last account after a signed-out open.
	SignedIn bool `json:"signedIn,omitempty"`
}

type chatData struct {
	Schema    int              `json:"schema,omitempty"`
	Users     []chatUser       `json:"users"`
	Threads   []chatThread     `json:"threads"`
	Installs  []chatInstall    `json:"installs,omitempty"`
	Statuses  []chatStatusNote `json:"statuses,omitempty"`
	Schedules []chatSchedule   `json:"schedules,omitempty"`
	Calls     []chatCall       `json:"calls,omitempty"`
	Reports   []chatReport     `json:"reports,omitempty"`
	// Audit records what staff did in Monitor, newest last, capped.
	Audit []chatAudit `json:"audit,omitempty"`
}

type chatThreadSync struct {
	Messages []chatMessage
	Updates  []chatMessage
	Removed  []int64
	Pinned   []int64
	Peer     chatPeerView
}

type chatInboxItem struct {
	ID         string `json:"id"`
	Username   string `json:"username"`
	Name       string `json:"name,omitempty"`
	LastText   string `json:"lastText,omitempty"`
	LastAt     int64  `json:"lastAt,omitempty"`
	LastID     int64  `json:"lastId,omitempty"`
	LastFrom   string `json:"lastFrom,omitempty"`
	LastStatus string `json:"lastStatus,omitempty"`
	Unread     int    `json:"unread,omitempty"`
	LastSeen   int64  `json:"lastSeen,omitempty"`
	Online     bool   `json:"online,omitempty"`
	PhotoRev   int64  `json:"photoRev,omitempty"`
	Blocked    bool   `json:"blocked,omitempty"`
	Group      bool   `json:"group,omitempty"`
	Members    int    `json:"members,omitempty"`
	Request    bool   `json:"request,omitempty"`
	// Pinned and Marked are always sent so an older list can tell them apart
	// from a server that does not know about them yet.
	Pinned bool `json:"pinned"`
	Marked bool `json:"marked"`
}

// chatPeerView is the other person, as far as ticks, presence, and photo go.
type chatPeerView struct {
	Delivered  int64
	Read       int64
	LastSeen   int64
	Online     bool
	PhotoRev   int64
	Name       string
	Blocked    bool
	Group      bool
	Members    []string
	Request    bool
	About      string
	Rules      string
	Announce   bool
	OwnerName  string
	AdminNames []string
	InviteExp  int64
	Vanish     int
	// LastID is the newest message id in the thread, so a client whose
	// cursor is past it (the server lost or restored older data) can reset.
	LastID int64
}

type chatRoom struct {
	mu     sync.Mutex
	saveMu sync.Mutex
	load   sync.Once
	// blobFailed is set when stored accounts could not be read, so a save
	// does not replace them with a smaller list.
	blobFailed bool
	data       chatData
	posts      map[string][]time.Time
	joins      map[string][]time.Time
	opens      map[string][]time.Time
	fresh      map[string][]time.Time
	rings      map[string][]time.Time
	loginFails map[string][]time.Time
	last       map[string]string
	seenSaved  map[string]int64
	blob       chatBlob
	file       string
	live       *chatHub
	// Saving to object storage is batched: many small changes in a short
	// time become one upload, and an unchanged copy is never sent again.
	blobMu    sync.Mutex
	blobTimer *time.Timer
	blobDue   time.Time
	blobSum   [32]byte
	// blobDirty is set when the last upload failed, so a retry (and the
	// save on shutdown) still sends it. blobRetry grows the wait between
	// retries so a storage outage is not hammered.
	blobDirty bool
	blobRetry int
}

func newChatRoom(up storage.Uploader) *chatRoom {
	var blob chatBlob
	if value, ok := up.(chatBlob); ok {
		blob = value
	}
	slog.Info("chat storage", "persistent", blob != nil)
	room := &chatRoom{
		posts:     map[string][]time.Time{},
		joins:     map[string][]time.Time{},
		opens:     map[string][]time.Time{},
		fresh:     map[string][]time.Time{},
		rings:     map[string][]time.Time{},
		last:      map[string]string{},
		seenSaved: map[string]int64{},
		blob:      blob,
		file:      filepath.Join(os.TempDir(), "socialsave-chat-accounts.json"),
		live:      newChatHub(),
	}
	go room.pumpSchedules()
	return room
}

func (c *chatRoom) register(ctx context.Context, ip, phone, email, username, password string) (chatUser, string, error) {
	c.ensure(ctx)
	phone, email, username, err := cleanAccount(phone, email, username)
	if err != nil {
		return chatUser{}, "", err
	}
	if blocked, message := chatReservedAccount(username, phone); blocked {
		return chatUser{}, "", chatRejected(message)
	}
	plain, hash, err := newChatToken()
	if err != nil {
		return chatUser{}, "", err
	}
	c.mu.Lock()
	if c.joins == nil {
		c.joins = map[string][]time.Time{}
	}
	if !c.allowLocked(c.joins, ip, chatJoinRate) {
		c.mu.Unlock()
		return chatUser{}, "", errs.RateLimited()
	}
	existingID, stored := "", ""
	for i := range c.data.Users {
		user := c.data.Users[i]
		if !chatAccountOverlaps(user, phone, email, username) {
			continue
		}
		if !chatSameSignIn(user, phone, email, username) {
			c.mu.Unlock()
			return chatUser{}, "", chatRejected(chatOverlapMessage(user, phone, email, username))
		}
		if user.Disabled {
			c.mu.Unlock()
			return chatUser{}, "", chatRejected("This account is disabled.")
		}
		if c.loginLockedLocked(user.ID) {
			c.mu.Unlock()
			return chatUser{}, "", chatLoginLocked()
		}
		existingID, stored = user.ID, user.PasswordHash
		break
	}
	c.mu.Unlock()
	clean, err := cleanChatPassword(password)
	if err != nil {
		return chatUser{}, "", err
	}

	// The password hash is slow on purpose, so it runs without holding the
	// chat lock; everyone else keeps chatting while one person signs in.
	hashed := ""
	if existingID == "" || stored == "" {
		hashed, err = newPasswordHash(clean)
		if err != nil {
			return chatUser{}, "", err
		}
	} else if !passwordMatches(stored, clean) {
		c.mu.Lock()
		c.noteLoginFailLocked(existingID)
		c.mu.Unlock()
		return chatUser{}, "", chatRejected("That password does not match.")
	}

	c.mu.Lock()
	if existingID != "" {
		index := -1
		for i := range c.data.Users {
			if c.data.Users[i].ID == existingID {
				index = i
				break
			}
		}
		// The account changed while the password was checked (a new
		// password or recovery): ask for a fresh try instead of guessing.
		if index < 0 || c.data.Users[index].PasswordHash != stored {
			c.mu.Unlock()
			return chatUser{}, "", chatRejected("Please try signing in again.")
		}
		user := &c.data.Users[index]
		if stored == "" {
			user.PasswordHash = hashed
		}
		c.clearLoginFailsLocked(existingID)
		keepSession(user, hash)
		user.RecoveryPlain = ""
		if code, _, err := ensureRecovery(user); err != nil {
			c.mu.Unlock()
			return chatUser{}, "", err
		} else if code != "" {
			user.RecoveryPlain = code
		}
		signed := *user
		user.RecoveryPlain = ""
		c.mu.Unlock()
		c.persist(ctx)
		signed.TokenHash = ""
		signed.Sessions = nil
		signed.PasswordHash = ""
		signed.RecoveryHash = ""
		signed.Saved = nil
		signed.Devices = nil
		return signed, plain, nil
	}
	// Someone may have taken the name while the hash was made.
	for _, other := range c.data.Users {
		if chatAccountOverlaps(other, phone, email, username) {
			c.mu.Unlock()
			return chatUser{}, "", chatRejected("Please try signing in again.")
		}
	}
	user := chatUser{
		ID:           newChatID("u"),
		Phone:        phone,
		Email:        email,
		Username:     username,
		TokenHash:    hash,
		Sessions:     []string{hash},
		Created:      time.Now().UnixMilli(),
		PasswordHash: hashed,
	}
	if code, codeHash, err := ensureRecovery(&user); err != nil {
		c.mu.Unlock()
		return chatUser{}, "", err
	} else if code != "" {
		user.RecoveryPlain = code
		_ = codeHash
	}
	c.data.Users = append(c.data.Users, user)
	c.data.Users[len(c.data.Users)-1].RecoveryPlain = ""
	c.mu.Unlock()
	c.persist(ctx)
	user.TokenHash = ""
	user.PasswordHash = ""
	user.Saved = nil
	user.RecoveryHash = ""
	return user, plain, nil
}

// Wrong passwords are counted per account, so guessing is slow even from
// many addresses: 10 misses in 15 minutes pause sign-in for that account.
const (
	chatLoginFailMax    = 10
	chatLoginFailWindow = 15 * time.Minute
)

func chatLoginLocked() error {
	return chatRejected("Too many wrong passwords. Wait 15 minutes, or use your recovery code.")
}

func (c *chatRoom) loginLockedLocked(userID string) bool {
	if c.loginFails == nil {
		return false
	}
	cutoff := time.Now().Add(-chatLoginFailWindow)
	kept := c.loginFails[userID][:0]
	for _, at := range c.loginFails[userID] {
		if at.After(cutoff) {
			kept = append(kept, at)
		}
	}
	if len(kept) == 0 {
		delete(c.loginFails, userID)
		return false
	}
	c.loginFails[userID] = kept
	return len(kept) >= chatLoginFailMax
}

func (c *chatRoom) noteLoginFailLocked(userID string) {
	if c.loginFails == nil {
		c.loginFails = map[string][]time.Time{}
	}
	c.loginFails[userID] = append(c.loginFails[userID], time.Now())
}

func (c *chatRoom) clearLoginFailsLocked(userID string) {
	if c.loginFails != nil {
		delete(c.loginFails, userID)
	}
}

func (c *chatRoom) userByToken(ctx context.Context, plain string) (chatUser, bool) {
	c.ensure(ctx)
	sum := sha256.Sum256([]byte(strings.TrimSpace(plain)))
	want := hex.EncodeToString(sum[:])
	c.mu.Lock()
	defer c.mu.Unlock()
	for _, user := range c.data.Users {
		if !sessionMatches(user, want) {
			continue
		}
		// A disabled account is signed out everywhere: none of its
		// sessions work until an admin turns it back on.
		if user.Disabled {
			return chatUser{}, false
		}
		user.TokenHash = ""
		user.Sessions = nil
		user.PasswordHash = ""
		user.Saved = nil
		user.RecoveryHash = ""
		return user, true
	}
	return chatUser{}, false
}

func sessionMatches(user chatUser, want string) bool {
	if user.TokenHash != "" && subtle.ConstantTimeCompare([]byte(user.TokenHash), []byte(want)) == 1 {
		return true
	}
	for _, hash := range user.Sessions {
		if hash != "" && subtle.ConstantTimeCompare([]byte(hash), []byte(want)) == 1 {
			return true
		}
	}
	return false
}

// keepSession remembers the newest sign-in and one earlier device.
// A third sign-in drops the oldest token.
func keepSession(user *chatUser, hash string) {
	kept := make([]string, 0, chatSessionKeep)
	seen := map[string]bool{}
	add := func(cur string) {
		if cur == "" || cur == hash || seen[cur] {
			return
		}
		seen[cur] = true
		kept = append(kept, cur)
	}
	for _, cur := range user.Sessions {
		add(cur)
	}
	add(user.TokenHash)
	kept = append(kept, hash)
	if len(kept) > chatSessionKeep {
		kept = kept[len(kept)-chatSessionKeep:]
	}
	user.Sessions = kept
	user.TokenHash = hash
	now := time.Now().UnixMilli()
	found := false
	for i := range user.Devices {
		if user.Devices[i].Hash == hash {
			user.Devices[i].Seen = now
			found = true
			break
		}
	}
	if !found {
		user.Devices = append(user.Devices, chatDevice{Hash: hash, Created: now, Seen: now})
	}
	alive := map[string]bool{}
	for _, cur := range user.Sessions {
		alive[cur] = true
	}
	nextDevices := make([]chatDevice, 0, len(user.Devices))
	for _, device := range user.Devices {
		if alive[device.Hash] {
			nextDevices = append(nextDevices, device)
		}
	}
	user.Devices = nextDevices
}

func (c *chatRoom) dropSession(ctx context.Context, plain string) {
	plain = strings.TrimSpace(plain)
	if plain == "" {
		return
	}
	c.ensure(ctx)
	sum := sha256.Sum256([]byte(plain))
	want := hex.EncodeToString(sum[:])
	c.mu.Lock()
	for i := range c.data.Users {
		user := &c.data.Users[i]
		if !sessionMatches(*user, want) {
			continue
		}
		next := make([]string, 0, len(user.Sessions))
		for _, hash := range user.Sessions {
			if subtle.ConstantTimeCompare([]byte(hash), []byte(want)) != 1 {
				next = append(next, hash)
			}
		}
		if subtle.ConstantTimeCompare([]byte(user.TokenHash), []byte(want)) == 1 {
			user.TokenHash = ""
			if n := len(next); n > 0 {
				user.TokenHash = next[n-1]
			}
		}
		if len(next) == 0 {
			user.Sessions = nil
		} else {
			user.Sessions = next
		}
		alive := map[string]bool{}
		for _, cur := range user.Sessions {
			alive[cur] = true
		}
		devices := make([]chatDevice, 0, len(user.Devices))
		for _, device := range user.Devices {
			if alive[device.Hash] {
				devices = append(devices, device)
			}
		}
		user.Devices = devices
		c.mu.Unlock()
		c.persist(ctx)
		return
	}
	c.mu.Unlock()
}

func (c *chatRoom) lookup(ctx context.Context, username string) (string, bool) {
	c.ensure(ctx)
	name := strings.ToLower(strings.TrimSpace(strings.TrimPrefix(username, "@")))
	c.mu.Lock()
	defer c.mu.Unlock()
	for _, user := range c.data.Users {
		if user.Username == name {
			return user.Username, true
		}
	}
	return "", false
}

func (c *chatRoom) inbox(ctx context.Context, userID string) []chatInboxItem {
	c.ensure(ctx)
	c.mu.Lock()
	seenDirty := c.touchLocked(userID)
	receiptDirty := false
	durableDirty := false
	me, _ := c.userLocked(userID)
	out := make([]chatInboxItem, 0)
	now := time.Now()
	for i := range c.data.Threads {
		thread := &c.data.Threads[i]
		if !onThread(thread, userID) {
			continue
		}
		if noteDelivered(thread, userID) {
			receiptDirty = true
		}
		if c.sweepThreadLocked(thread) {
			durableDirty = true
		}
		var item chatInboxItem
		if len(thread.Members) > 0 {
			item = chatInboxItem{
				ID:      thread.ID,
				Name:    thread.Title,
				Group:   true,
				Members: len(thread.Members),
				Unread:  unreadCount(thread, userID),
			}
		} else {
			otherID := thread.B
			if otherID == userID {
				otherID = thread.A
			}
			other, _ := c.userLocked(otherID)
			item = chatInboxItem{
				ID:       thread.ID,
				Username: other.Username,
				Name:     seenNameLocked(c.data, userID, other.Username),
				Unread:   unreadCount(thread, userID),
				LastSeen: other.LastSeen,
				Online:   chatOnline(other.LastSeen, now),
				PhotoRev: other.PhotoRev,
				Blocked:  chatNamed(c.userBlockedLocked(userID), other.Username),
				Request:  c.holdsRequestLocked(thread) && thread.Request == userID,
			}
			if !c.sharesPresenceLocked(userID, other, "lastSeen") {
				item.LastSeen = 0
			}
			if !c.sharesPresenceLocked(userID, other, "online") {
				item.Online = false
			}
			if !c.sharesPresenceLocked(userID, other, "photo") {
				item.PhotoRev = 0
			}
		}
		if n := len(thread.Messages); n > 0 {
			last := thread.Messages[n-1]
			item.LastText = last.Text
			item.LastAt = last.At
			item.LastID = last.ID
			item.LastFrom = last.Name
			item.LastStatus = chatStatus(thread, userID, last)
			if item.LastStatus == "read" && !c.receiptsSharedLocked(thread) {
				item.LastStatus = "delivered"
			}
		}
		if chatNamed(me.Pins, thread.ID) {
			item.Pinned = true
		}
		if chatNamed(me.UnreadMarks, thread.ID) {
			item.Marked = true
			if item.Unread < 1 {
				item.Unread = 1
			}
		}
		out = append(out, item)
	}
	for i := 1; i < len(out); i++ {
		for j := i; j > 0 && out[j].LastAt > out[j-1].LastAt; j-- {
			out[j], out[j-1] = out[j-1], out[j]
		}
	}
	c.mu.Unlock()
	c.persistInboxDirty(ctx, durableDirty, seenDirty || receiptDirty)
	return out
}

// persistInboxDirty saves durable thread changes promptly. Presence and
// delivery receipts stay in memory and reach object storage later.
func (c *chatRoom) persistInboxDirty(ctx context.Context, durable, ephemeral bool) {
	if durable {
		c.persist(ctx)
		return
	}
	if ephemeral {
		c.persistEphemeral(ctx)
	}
}

func (c *chatRoom) open(ctx context.Context, userID, username string, seen *string) (chatThread, string, string, error) {
	c.ensure(ctx)
	name := strings.ToLower(strings.TrimSpace(strings.TrimPrefix(username, "@")))
	c.mu.Lock()
	var other chatUser
	found := false
	for _, user := range c.data.Users {
		if user.Username == name {
			other = user
			found = true
			break
		}
	}
	if !found {
		c.mu.Unlock()
		return chatThread{}, "", "", chatRejected("No Social Save user has that username.")
	}
	if other.ID == userID {
		c.mu.Unlock()
		return chatThread{}, "", "", chatRejected("That is your own username.")
	}
	label := seenNameLocked(c.data, userID, other.Username)
	dirty := false
	if seen != nil {
		next, err := saveSeenLocked(&c.data, userID, other.Username, *seen)
		if err != nil {
			c.mu.Unlock()
			return chatThread{}, "", "", err
		}
		label = next
		dirty = true
	}
	for _, thread := range c.data.Threads {
		if threadPairs(thread, userID, other.ID) {
			c.mu.Unlock()
			if dirty {
				c.persist(ctx)
			}
			return thread, other.Username, label, nil
		}
	}
	request := ""
	if other.Privacy.Requests {
		request = other.ID
	}
	thread := chatThread{ID: newChatID("t"), A: userID, B: other.ID, Next: 1, Request: request}
	c.data.Threads = append(c.data.Threads, thread)
	c.mu.Unlock()
	c.persist(ctx)
	return thread, other.Username, label, nil
}

func (c *chatRoom) since(ctx context.Context, userID, threadID string, after, sinceMs int64) (chatThreadSync, error) {
	c.ensure(ctx)
	c.mu.Lock()
	thread := c.threadLocked(threadID)
	if thread == nil {
		c.mu.Unlock()
		return chatThreadSync{}, chatRejected("That chat was not found.")
	}
	member := onThread(thread, userID)
	if !member {
		viewer, ok := c.userLocked(userID)
		// Monitor can open a group it does not belong to. Direct chats stay closed.
		if !ok || !chatCan(viewer, permGroupsView) || len(thread.Members) == 0 {
			c.mu.Unlock()
			return chatThreadSync{}, chatRejected("That chat was not found.")
		}
	}
	seenDirty := c.touchLocked(userID)
	receiptDirty := member && noteDelivered(thread, userID)
	durableDirty := c.sweepThreadLocked(thread)
	out := make([]chatMessage, 0)
	updates := make([]chatMessage, 0)
	for _, item := range thread.Messages {
		item.Status = chatStatus(thread, userID, item)
		if item.Status == "read" && !c.receiptsSharedLocked(thread) {
			item.Status = "delivered"
		}
		if item.ID > after {
			out = append(out, item)
			continue
		}
		if after > 0 && item.Touched > 0 && (sinceMs <= 0 || item.Touched >= sinceMs) {
			updates = append(updates, item)
		}
	}
	seen := peerSeen(thread, userID)
	peer := chatPeerView{
		Delivered: seen.Delivered,
		Read:      seen.Read,
		LastID:    thread.Next - 1,
	}
	if len(thread.Members) > 0 {
		peer.Name = thread.Title
		peer.Group = true
		peer.Members = append([]string(nil), thread.MemberNames(c)...)
		peer.About = thread.About
		peer.Rules = thread.Rules
		peer.Announce = thread.Announce
		peer.InviteExp = thread.InviteExp
		if owner, ok := c.userLocked(thread.Owner); ok {
			peer.OwnerName = owner.Username
		}
		for _, id := range thread.Admins {
			if person, ok := c.userLocked(id); ok && person.Username != "" {
				peer.AdminNames = append(peer.AdminNames, person.Username)
			}
		}
		now := time.Now()
		for _, id := range thread.others(userID) {
			other, ok := c.userLocked(id)
			if !ok {
				continue
			}
			if other.LastSeen > peer.LastSeen {
				peer.LastSeen = other.LastSeen
			}
			if chatOnline(other.LastSeen, now) {
				peer.Online = true
			}
		}
	} else {
		otherID := thread.B
		if otherID == userID {
			otherID = thread.A
		}
		other, _ := c.userLocked(otherID)
		peer.LastSeen = other.LastSeen
		peer.Online = chatOnline(other.LastSeen, time.Now())
		peer.PhotoRev = other.PhotoRev
		if !c.sharesPresenceLocked(userID, other, "lastSeen") {
			peer.LastSeen = 0
		}
		if !c.sharesPresenceLocked(userID, other, "online") {
			peer.Online = false
		}
		if !c.sharesPresenceLocked(userID, other, "photo") {
			peer.PhotoRev = 0
		}
		peer.Name = seenNameLocked(c.data, userID, other.Username)
		peer.Blocked = chatNamed(c.userBlockedLocked(userID), other.Username)
		peer.Request = c.holdsRequestLocked(thread) && thread.Request == userID
	}
	peer.Vanish = thread.Vanish
	var removed []int64
	if len(thread.Removed) > 0 {
		removed = append([]int64(nil), thread.Removed...)
	}
	pinned := append([]int64(nil), thread.Pinned...)
	c.mu.Unlock()
	c.persistInboxDirty(ctx, durableDirty, seenDirty || receiptDirty)
	return chatThreadSync{Messages: out, Updates: updates, Removed: removed, Pinned: pinned, Peer: peer}, nil
}

func (c *chatRoom) unsend(ctx context.Context, user chatUser, threadID string, id int64) error {
	if id < 1 {
		return chatRejected("That message was not found.")
	}
	c.ensure(ctx)
	c.mu.Lock()
	thread := c.threadLocked(threadID)
	if thread == nil || !onThread(thread, user.ID) {
		c.mu.Unlock()
		return chatRejected("That chat was not found.")
	}
	index := -1
	for i := range thread.Messages {
		if thread.Messages[i].ID != id {
			continue
		}
		if thread.Messages[i].From != user.ID {
			c.mu.Unlock()
			return chatRejected("You can only unsend your own message.")
		}
		index = i
		break
	}
	if index < 0 {
		c.mu.Unlock()
		return chatRejected("That message was not found.")
	}
	thread.Messages = append(thread.Messages[:index], thread.Messages[index+1:]...)
	thread.Removed = rememberRemoved(thread.Removed, id)
	thread.Pinned = dropPinned(thread.Pinned, id)
	a, b := thread.A, thread.B
	c.mu.Unlock()
	c.persist(ctx)
	c.announceRemoved(a, b, threadID, id)
	return nil
}

func rememberRemoved(ids []int64, id int64) []int64 {
	for _, cur := range ids {
		if cur == id {
			return ids
		}
	}
	ids = append(ids, id)
	if len(ids) > chatRemovedKeep {
		ids = append([]int64(nil), ids[len(ids)-chatRemovedKeep:]...)
	}
	return ids
}

func (c *chatRoom) markRead(ctx context.Context, userID, threadID string, id int64) error {
	c.ensure(ctx)
	c.mu.Lock()
	thread := c.threadLocked(threadID)
	if thread == nil || !onThread(thread, userID) {
		c.mu.Unlock()
		return chatRejected("That chat was not found.")
	}
	cleared := c.clearUnreadLocked(userID, thread.ID)
	last := int64(0)
	if n := len(thread.Messages); n > 0 {
		last = thread.Messages[n-1].ID
	}
	if id <= 0 || id > last {
		id = last
	}
	if thread.Seen == nil {
		thread.Seen = map[string]chatSeen{}
	}
	cur := thread.Seen[userID]
	if cur.Read >= id && cur.Delivered >= id {
		c.mu.Unlock()
		if cleared {
			c.persistEphemeral(ctx)
		}
		return nil
	}
	now := time.Now().UnixMilli()
	if id > cur.Read {
		cur.Read = id
		cur.ReadAt = now
	}
	if cur.Delivered < cur.Read {
		cur.Delivered = cur.Read
		if cur.DeliveredAt == 0 {
			cur.DeliveredAt = now
		}
	}
	thread.Seen[userID] = cur
	others := thread.others(userID)
	threadID = thread.ID
	readAt := cur.Read
	share := c.receiptsSharedLocked(thread)
	c.mu.Unlock()
	c.persistEphemeral(ctx)
	if share {
		for _, other := range others {
			c.announceRead(other, threadID, readAt)
		}
	}
	return nil
}

func (c *chatRoom) post(ctx context.Context, user chatUser, threadID, text string, reply int64) (chatMessage, error) {
	c.ensure(ctx)
	clean, err := cleanChatText(text)
	if err != nil {
		return chatMessage{}, err
	}
	c.mu.Lock()
	if !c.allowLocked(c.posts, user.ID, chatPostRate) {
		c.mu.Unlock()
		return chatMessage{}, errs.RateLimited()
	}
	if c.last[user.ID] == clean && c.recentSameLocked(user.ID, clean) {
		c.mu.Unlock()
		return chatMessage{}, chatRejected("You just sent that.")
	}
	thread := c.threadLocked(threadID)
	if thread == nil || !onThread(thread, user.ID) {
		c.mu.Unlock()
		return chatMessage{}, chatRejected("That chat was not found.")
	}
	if err := c.refuseDirectLocked(thread, user); err != nil {
		c.mu.Unlock()
		return chatMessage{}, err
	}
	if err := c.gatePostLocked(thread, user); err != nil {
		c.mu.Unlock()
		return chatMessage{}, err
	}
	replyName, replyText, err := replyOf(thread, reply)
	if err != nil {
		c.mu.Unlock()
		return chatMessage{}, err
	}
	item := c.appendMessageLocked(thread, user, clean, chatExtra{
		Reply: reply, ReplyName: replyName, ReplyText: replyText,
	})
	c.last[user.ID] = clean
	a, b := thread.A, thread.B
	c.mu.Unlock()
	c.persist(ctx)
	item.Status = "sent"
	c.announce(ctx, a, b, threadID, item)
	return item, nil
}

func (c *chatRoom) postVoice(ctx context.Context, user chatUser, threadID string, body []byte, ms int, levels string, reply int64) (chatMessage, error) {
	if len(body) == 0 || len(body) > chatVoiceMax {
		return chatMessage{}, chatRejected("That voice note is too large.")
	}
	if ms < 400 || ms > 65000 {
		return chatMessage{}, chatRejected("Voice notes can be up to one minute.")
	}
	kind, _ := voiceKind(body)
	if kind == "" {
		return chatMessage{}, chatRejected("That voice note could not be played.")
	}
	c.ensure(ctx)
	c.mu.Lock()
	if !c.allowLocked(c.posts, user.ID, chatPostRate) {
		c.mu.Unlock()
		return chatMessage{}, errs.RateLimited()
	}
	thread := c.threadLocked(threadID)
	if thread == nil || !onThread(thread, user.ID) {
		c.mu.Unlock()
		return chatMessage{}, chatRejected("That chat was not found.")
	}
	if err := c.refuseDirectLocked(thread, user); err != nil {
		c.mu.Unlock()
		return chatMessage{}, err
	}
	if err := c.gatePostLocked(thread, user); err != nil {
		c.mu.Unlock()
		return chatMessage{}, err
	}
	if _, _, err := replyOf(thread, reply); err != nil {
		c.mu.Unlock()
		return chatMessage{}, err
	}
	c.mu.Unlock()
	id := newChatID("v")
	if err := c.putBlob(ctx, "chat/voices/"+id, body); err != nil {
		slog.Info("chat voice save failed")
		return chatMessage{}, chatRejected("That voice note could not be sent.")
	}
	c.mu.Lock()
	thread = c.threadLocked(threadID)
	if thread == nil || !onThread(thread, user.ID) {
		c.mu.Unlock()
		return chatMessage{}, chatRejected("That chat was not found.")
	}
	if err := c.refuseDirectLocked(thread, user); err != nil {
		c.mu.Unlock()
		return chatMessage{}, err
	}
	if err := c.gatePostLocked(thread, user); err != nil {
		c.mu.Unlock()
		return chatMessage{}, err
	}
	replyName, replyText, err := replyOf(thread, reply)
	if err != nil {
		c.mu.Unlock()
		return chatMessage{}, err
	}
	item := c.appendMessageLocked(thread, user, "Voice message", chatExtra{
		Reply: reply, ReplyName: replyName, ReplyText: replyText,
		Voice: id, VoiceMs: ms, VoiceLevels: chatVoiceLevels(levels), VoiceType: kind,
	})
	a, b := thread.A, thread.B
	c.mu.Unlock()
	c.persist(ctx)
	item.Status = "sent"
	c.announce(ctx, a, b, threadID, item)
	return item, nil
}

func (c *chatRoom) postPhoto(ctx context.Context, user chatUser, threadID string, body []byte, caption string, reply int64) (chatMessage, error) {
	if len(body) == 0 || len(body) > chatPhotoMax {
		return chatMessage{}, chatRejected("That photo is too large.")
	}
	kind := imageKind(body)
	if kind == "" {
		return chatMessage{}, chatRejected("Choose a JPEG or PNG photo.")
	}
	text := "Photo"
	if strings.TrimSpace(caption) != "" {
		clean, err := cleanChatText(caption)
		if err != nil {
			return chatMessage{}, err
		}
		text = clean
	}
	c.ensure(ctx)
	c.mu.Lock()
	if !c.allowLocked(c.posts, user.ID, chatPostRate) {
		c.mu.Unlock()
		return chatMessage{}, errs.RateLimited()
	}
	thread := c.threadLocked(threadID)
	if thread == nil || !onThread(thread, user.ID) {
		c.mu.Unlock()
		return chatMessage{}, chatRejected("That chat was not found.")
	}
	if err := c.refuseDirectLocked(thread, user); err != nil {
		c.mu.Unlock()
		return chatMessage{}, err
	}
	if err := c.gatePostLocked(thread, user); err != nil {
		c.mu.Unlock()
		return chatMessage{}, err
	}
	replyName, replyText, err := replyOf(thread, reply)
	if err != nil {
		c.mu.Unlock()
		return chatMessage{}, err
	}
	photoType := "png"
	if kind == "image/jpeg" {
		photoType = "jpeg"
	}
	// The bytes are kept so the other phone can fetch them even when the
	// sender is offline. They are also handed over live when possible.
	id := newChatID("p")
	item := c.appendMessageLocked(thread, user, text, chatExtra{
		Reply: reply, ReplyName: replyName, ReplyText: replyText,
		Photo: id, PhotoType: photoType,
	})
	a, b := thread.A, thread.B
	c.mu.Unlock()
	if key, err := chatBlobKey("chat/images/", id); err == nil {
		if err := c.putBlob(ctx, key, body); err != nil {
			slog.Info("chat image save failed")
		}
	}
	c.persist(ctx)
	item.Status = "sent"
	c.announce(ctx, a, b, threadID, item)
	return item, nil
}

func (c *chatRoom) appendMessageLocked(thread *chatThread, user chatUser, text string, extra chatExtra) chatMessage {
	if thread.Next < 1 {
		thread.Next = 1
	}
	item := chatMessage{
		ID:          thread.Next,
		From:        user.ID,
		Name:        user.Username,
		Text:        text,
		At:          time.Now().UnixMilli(),
		Voice:       extra.Voice,
		VoiceMs:     extra.VoiceMs,
		VoiceLevels: extra.VoiceLevels,
		VoiceType:   extra.VoiceType,
		Reply:       extra.Reply,
		ReplyName:   extra.ReplyName,
		ReplyText:   extra.ReplyText,
		Photo:       extra.Photo,
		PhotoType:   extra.PhotoType,
		Song:        extra.Song,
		SongName:    extra.SongName,
		SongMs:      extra.SongMs,
		SongType:    extra.SongType,
		Poll:        extra.Poll,
		Card:        extra.Card,
		Place:       extra.Place,
		Call:        extra.Call,
		CallMs:      extra.CallMs,
		File:        extra.File,
		FileName:    extra.FileName,
		FileType:    extra.FileType,
		FileSize:    extra.FileSize,
		Clip:        extra.Clip,
	}
	if thread.Vanish > 0 && item.Call == "" {
		item.Expires = item.At + int64(thread.Vanish)*1000
	}
	if extra.Voice == "" && extra.Photo == "" && extra.Song == "" && extra.File == "" {
		item.Links = chatLinks(text)
	}
	thread.Next++
	thread.Messages = append(thread.Messages, item)
	if len(thread.Messages) > chatKeep {
		thread.Messages = append([]chatMessage(nil), thread.Messages[len(thread.Messages)-chatKeep:]...)
	}
	return item
}

func (c *chatRoom) setPhoto(ctx context.Context, userID string, body []byte) (int64, error) {
	if len(body) == 0 || len(body) > chatPhotoMax {
		return 0, chatRejected("That photo is too large.")
	}
	if imageKind(body) == "" {
		return 0, chatRejected("Choose a JPEG or PNG photo.")
	}
	c.ensure(ctx)
	if err := c.putBlob(ctx, "chat/avatars/"+userID, body); err != nil {
		slog.Info("chat photo save failed")
		return 0, chatRejected("That photo could not be saved.")
	}
	rev := time.Now().UnixMilli()
	c.mu.Lock()
	found := false
	for i := range c.data.Users {
		if c.data.Users[i].ID == userID {
			c.data.Users[i].PhotoRev = rev
			found = true
			break
		}
	}
	c.mu.Unlock()
	if !found {
		return 0, chatRejected("Register a phone number or email to use chat.")
	}
	c.persist(ctx)
	return rev, nil
}

func (c *chatRoom) photo(ctx context.Context, viewerID, username string) ([]byte, string, error) {
	c.ensure(ctx)
	name := strings.ToLower(strings.TrimSpace(strings.TrimPrefix(username, "@")))
	c.mu.Lock()
	var id string
	var rev int64
	var owner chatUser
	for _, user := range c.data.Users {
		if user.Username == name {
			id = user.ID
			rev = user.PhotoRev
			owner = user
			break
		}
	}
	if id != "" && !c.sharesPresenceLocked(viewerID, owner, "photo") {
		c.mu.Unlock()
		return nil, "", os.ErrNotExist
	}
	c.mu.Unlock()
	if id == "" || rev == 0 {
		return nil, "", os.ErrNotExist
	}
	if link := c.publicBlob("chat/avatars/" + id); link != "" {
		return nil, "", &chatOffload{link: link}
	}
	body, err := c.getBlob(ctx, "chat/avatars/"+id)
	if err != nil {
		return nil, "", os.ErrNotExist
	}
	kind := imageKind(body)
	if kind == "" {
		return nil, "", os.ErrNotExist
	}
	return body, kind, nil
}

func (c *chatRoom) voiceFor(ctx context.Context, userID, voiceID string) ([]byte, string, error) {
	key, err := chatBlobKey("chat/voices/", voiceID)
	if err != nil {
		return nil, "", os.ErrNotExist
	}
	c.ensure(ctx)
	c.mu.Lock()
	kind := ""
	for _, thread := range c.data.Threads {
		if !onThread(&thread, userID) {
			continue
		}
		for _, message := range thread.Messages {
			if message.Voice == voiceID {
				kind = message.VoiceType
				break
			}
		}
		if kind != "" {
			break
		}
	}
	c.mu.Unlock()
	if kind == "" {
		return nil, "", os.ErrNotExist
	}
	if link := c.publicBlob(key); link != "" {
		return nil, "", &chatOffload{link: link}
	}
	body, err := c.getBlob(ctx, key)
	if err != nil || len(body) == 0 {
		return nil, "", os.ErrNotExist
	}
	return body, voiceContentType(kind), nil
}

func (c *chatRoom) imageFor(ctx context.Context, userID, imageID string) ([]byte, string, error) {
	key, err := chatBlobKey("chat/images/", imageID)
	if err != nil {
		return nil, "", os.ErrNotExist
	}
	c.ensure(ctx)
	c.mu.Lock()
	found := false
	for _, thread := range c.data.Threads {
		if !onThread(&thread, userID) {
			continue
		}
		for _, message := range thread.Messages {
			if message.Photo == imageID {
				found = true
				break
			}
		}
		if found {
			break
		}
	}
	c.mu.Unlock()
	if !found {
		return nil, "", os.ErrNotExist
	}
	if link := c.publicBlob(key); link != "" {
		return nil, "", &chatOffload{link: link}
	}
	body, err := c.getBlob(ctx, key)
	if err != nil || len(body) == 0 {
		return nil, "", os.ErrNotExist
	}
	kind := imageKind(body)
	if kind == "" {
		return nil, "", os.ErrNotExist
	}
	return body, kind, nil
}

func (c *chatRoom) presence(ctx context.Context, username string) (int64, bool, int64) {
	c.ensure(ctx)
	name := strings.ToLower(strings.TrimSpace(strings.TrimPrefix(username, "@")))
	c.mu.Lock()
	defer c.mu.Unlock()
	for _, user := range c.data.Users {
		if user.Username == name {
			return user.LastSeen, chatOnline(user.LastSeen, time.Now()), user.PhotoRev
		}
	}
	return 0, false, 0
}

// touchLocked records that this account is in the chat. It writes that time
// to storage at most once every chatSeenPersist, so a poll does not save the bucket.
func (c *chatRoom) touchLocked(userID string) bool {
	now := time.Now().UnixMilli()
	if c.seenSaved == nil {
		c.seenSaved = map[string]int64{}
	}
	for i := range c.data.Users {
		if c.data.Users[i].ID != userID {
			continue
		}
		c.data.Users[i].LastSeen = now
		if now-c.seenSaved[userID] < chatSeenPersist.Milliseconds() {
			return false
		}
		c.seenSaved[userID] = now
		return true
	}
	return false
}

func (c *chatRoom) userLocked(id string) (chatUser, bool) {
	for _, user := range c.data.Users {
		if user.ID == id {
			user.TokenHash = ""
			return user, true
		}
	}
	return chatUser{}, false
}

func (c *chatRoom) putBlob(ctx context.Context, key string, body []byte) error {
	if strings.Contains(key, "..") || strings.Trim(key, "/") == "" {
		return errors.New("bad object key")
	}
	if c.blob != nil {
		saveCtx, cancel := context.WithTimeout(ctx, 12*time.Second)
		defer cancel()
		return c.blob.PutBytes(saveCtx, key, body)
	}
	path, err := c.localBlob(key)
	if err != nil {
		return err
	}
	if err := os.MkdirAll(filepath.Dir(path), 0o700); err != nil {
		return err
	}
	return os.WriteFile(path, body, 0o600)
}

func (c *chatRoom) getBlob(ctx context.Context, key string) ([]byte, error) {
	if c.blob != nil {
		loadCtx, cancel := context.WithTimeout(ctx, 12*time.Second)
		defer cancel()
		return c.blob.GetBytes(loadCtx, key)
	}
	path, err := c.localBlob(key)
	if err != nil {
		return nil, err
	}
	return os.ReadFile(path)
}

// publicBlob is a Cloudflare URL for a chat file. Empty means this process
// still has to send the bytes, which is what tests and a machine without R2 do.
func (c *chatRoom) publicBlob(key string) string {
	if c == nil || c.blob == nil || key == "" {
		return ""
	}
	opener, ok := c.blob.(interface {
		PublicGet(string) (string, error)
	})
	if !ok {
		return ""
	}
	link, err := opener.PublicGet(key)
	if err != nil {
		return ""
	}
	parsed, err := url.Parse(link)
	if err != nil || parsed.Host == "" {
		return ""
	}
	if parsed.Scheme != "https" && parsed.Scheme != "http" {
		return ""
	}
	host := strings.ToLower(parsed.Hostname())
	if host == "localhost" || host == "127.0.0.1" || strings.HasSuffix(host, "onrender.com") {
		return ""
	}
	return link
}

// chatOffload means the phone should fetch the file from object storage.
type chatOffload struct {
	link string
}

func (e *chatOffload) Error() string {
	return "chat file is on object storage"
}

func (c *chatRoom) localBlob(key string) (string, error) {
	key = strings.Trim(key, "/")
	if key == "" || strings.Contains(key, "..") {
		return "", errors.New("bad object key")
	}
	return filepath.Join(filepath.Dir(c.file), filepath.FromSlash(key)), nil
}

func noteDelivered(thread *chatThread, userID string) bool {
	last := int64(0)
	if n := len(thread.Messages); n > 0 {
		last = thread.Messages[n-1].ID
	}
	if last == 0 {
		return false
	}
	if thread.Seen == nil {
		thread.Seen = map[string]chatSeen{}
	}
	cur := thread.Seen[userID]
	if cur.Delivered >= last {
		return false
	}
	now := time.Now().UnixMilli()
	cur.Delivered = last
	cur.DeliveredAt = now
	if cur.Delivered < cur.Read {
		cur.Delivered = cur.Read
		if cur.DeliveredAt == 0 {
			cur.DeliveredAt = now
		}
	}
	thread.Seen[userID] = cur
	return true
}

func unreadCount(thread *chatThread, userID string) int {
	seen := int64(0)
	if thread.Seen != nil {
		seen = thread.Seen[userID].Read
	}
	count := 0
	for _, message := range thread.Messages {
		if message.ID > seen && message.From != userID {
			count++
		}
	}
	return count
}

func peerSeen(thread *chatThread, userID string) chatSeen {
	if len(thread.Members) > 0 {
		if thread.Seen == nil {
			return chatSeen{}
		}
		var out chatSeen
		started := false
		for _, id := range thread.Members {
			if id == userID {
				continue
			}
			cur := thread.Seen[id]
			if !started {
				out = cur
				started = true
				continue
			}
			if cur.Delivered < out.Delivered {
				out.Delivered = cur.Delivered
				out.DeliveredAt = cur.DeliveredAt
			}
			if cur.Read < out.Read {
				out.Read = cur.Read
				out.ReadAt = cur.ReadAt
			}
		}
		if !started {
			return chatSeen{}
		}
		return out
	}
	other := thread.A
	if other == userID {
		other = thread.B
	}
	if thread.Seen == nil {
		return chatSeen{}
	}
	return thread.Seen[other]
}

func onThread(thread *chatThread, userID string) bool {
	if thread == nil || userID == "" {
		return false
	}
	if len(thread.Members) > 0 {
		for _, id := range thread.Members {
			if id == userID {
				return true
			}
		}
		return false
	}
	return thread.A == userID || thread.B == userID
}

func (thread *chatThread) others(userID string) []string {
	if len(thread.Members) > 0 {
		out := make([]string, 0, len(thread.Members))
		for _, id := range thread.Members {
			if id != userID {
				out = append(out, id)
			}
		}
		return out
	}
	other := thread.B
	if other == userID {
		other = thread.A
	}
	if other == "" || other == userID {
		return nil
	}
	return []string{other}
}

func (thread *chatThread) MemberNames(c *chatRoom) []string {
	names := make([]string, 0, len(thread.Members))
	for _, id := range thread.Members {
		user, ok := c.userLocked(id)
		if ok && user.Username != "" {
			names = append(names, user.Username)
		}
	}
	return names
}

func chatNamed(list []string, name string) bool {
	name = strings.ToLower(name)
	if name == "" {
		return false
	}
	for _, item := range list {
		if strings.ToLower(item) == name {
			return true
		}
	}
	return false
}

func (c *chatRoom) userBlockedLocked(userID string) []string {
	for _, user := range c.data.Users {
		if user.ID == userID {
			return user.Blocked
		}
	}
	return nil
}

func (c *chatRoom) refuseDirectLocked(thread *chatThread, user chatUser) error {
	if thread == nil || len(thread.Members) > 0 {
		return nil
	}
	otherID := thread.B
	if otherID == user.ID {
		otherID = thread.A
	}
	other, ok := c.userLocked(otherID)
	if !ok {
		return nil
	}
	if chatNamed(user.Blocked, other.Username) {
		return chatRejected("You blocked this person.")
	}
	if chatNamed(other.Blocked, user.Username) {
		return chatRejected("This person is not receiving messages.")
	}
	return nil
}

func chatStatus(thread *chatThread, viewerID string, message chatMessage) string {
	if message.From != viewerID || message.ID == 0 {
		return ""
	}
	seen := peerSeen(thread, viewerID)
	if seen.Read >= message.ID {
		return "read"
	}
	if seen.Delivered >= message.ID {
		return "delivered"
	}
	return "sent"
}

func (c *chatRoom) recentSameLocked(userID, text string) bool {
	for _, thread := range c.data.Threads {
		if !onThread(&thread, userID) {
			continue
		}
		if n := len(thread.Messages); n > 0 {
			last := thread.Messages[n-1]
			if last.Voice != "" || last.Photo != "" {
				continue
			}
			if last.From == userID && last.Text == text && time.Since(time.UnixMilli(last.At)) < 15*time.Second {
				return true
			}
		}
	}
	return false
}

func replyOf(thread *chatThread, id int64) (string, string, error) {
	if id <= 0 {
		return "", "", nil
	}
	for i := len(thread.Messages) - 1; i >= 0; i-- {
		item := thread.Messages[i]
		if item.ID != id {
			continue
		}
		label := strings.TrimSpace(item.Text)
		if item.Voice != "" {
			label = "Voice message"
		} else if item.Photo != "" && (label == "" || label == "Photo") {
			label = "Photo"
		}
		runes := []rune(label)
		if len(runes) > 80 {
			label = string(runes[:80])
		}
		return item.Name, label, nil
	}
	return "", "", chatRejected("That message is no longer in this chat.")
}

func (c *chatRoom) threadLocked(id string) *chatThread {
	for i := range c.data.Threads {
		if c.data.Threads[i].ID == id {
			return &c.data.Threads[i]
		}
	}
	return nil
}

func chatOnline(lastSeen int64, now time.Time) bool {
	if lastSeen <= 0 {
		return false
	}
	age := now.UnixMilli() - lastSeen
	return age >= 0 && age < chatOnlineFor.Milliseconds()
}

func chatBlobKey(prefix, id string) (string, error) {
	if id == "" || len(id) > 40 || strings.Contains(id, "..") {
		return "", os.ErrNotExist
	}
	for _, r := range id {
		if (r < 'a' || r > 'z') && (r < '0' || r > '9') {
			return "", os.ErrNotExist
		}
	}
	return prefix + id, nil
}

func imageKind(body []byte) string {
	if len(body) >= 8 && bytes.Equal(body[:8], []byte{0x89, 'P', 'N', 'G', 0x0D, 0x0A, 0x1A, 0x0A}) {
		return "image/png"
	}
	if len(body) >= 3 && body[0] == 0xFF && body[1] == 0xD8 && body[2] == 0xFF {
		return "image/jpeg"
	}
	return ""
}

func voiceKind(body []byte) (string, string) {
	if len(body) >= 12 && string(body[4:8]) == "ftyp" {
		return "m4a", "audio/mp4"
	}
	if len(body) >= 12 && string(body[:4]) == "RIFF" && string(body[8:12]) == "WAVE" {
		return "wav", "audio/wav"
	}
	if len(body) >= 4 && string(body[:4]) == "OggS" {
		return "ogg", "audio/ogg"
	}
	if len(body) >= 4 && body[0] == 0x1A && body[1] == 0x45 && body[2] == 0xDF && body[3] == 0xA3 {
		return "webm", "audio/webm"
	}
	return "", ""
}

func voiceContentType(kind string) string {
	switch kind {
	case "wav":
		return "audio/wav"
	case "ogg":
		return "audio/ogg"
	case "webm":
		return "audio/webm"
	default:
		return "audio/mp4"
	}
}

func threadPairs(thread chatThread, a, b string) bool {
	return (thread.A == a && thread.B == b) || (thread.A == b && thread.B == a)
}

func (c *chatRoom) allowLocked(bucket map[string][]time.Time, key string, limit int) bool {
	now := time.Now()
	kept := bucket[key][:0]
	for _, hit := range bucket[key] {
		if now.Sub(hit) <= time.Minute {
			kept = append(kept, hit)
		}
	}
	if len(kept) >= limit {
		bucket[key] = kept
		return false
	}
	bucket[key] = append(kept, now)
	return true
}

func (c *chatRoom) ensure(ctx context.Context) {
	c.load.Do(func() {
		fileData := readChatFile(c.file)
		remote := chatData{}
		failed := false
		if c.blob != nil {
			var err error
			for attempt := 0; attempt < 3; attempt++ {
				loadCtx, cancel := context.WithTimeout(context.WithoutCancel(ctx), 10*time.Second)
				var body []byte
				body, err = c.blob.GetBytes(loadCtx, chatKey)
				cancel()
				if err == nil {
					remote = decodeChat(body)
					break
				}
				if errors.Is(err, os.ErrNotExist) {
					err = nil
					break
				}
				time.Sleep(time.Duration(attempt+1) * time.Second)
			}
			if err != nil {
				failed = true
				slog.Warn("chat storage load failed; saves to storage are paused")
			}
		}
		best := fileData
		if chatRicher(remote, fileData) {
			best = remote
		}
		c.mu.Lock()
		c.blobFailed = failed
		c.data = best
		if c.data.Schema < chatSchema {
			c.data.Schema = chatSchema
		}
		c.mu.Unlock()
	})
}

func chatRicher(a, b chatData) bool {
	if len(a.Users) != len(b.Users) {
		return len(a.Users) > len(b.Users)
	}
	if len(a.Installs) != len(b.Installs) {
		return len(a.Installs) > len(b.Installs)
	}
	return chatLatest(a) > chatLatest(b)
}

func chatLatest(data chatData) int64 {
	var last int64
	for _, thread := range data.Threads {
		for _, item := range thread.Messages {
			if item.At > last {
				last = item.At
			}
		}
	}
	for _, install := range data.Installs {
		if install.Seen > last {
			last = install.Seen
		}
	}
	return last
}

// chatBlobDelay batches uploads of the chat store. Every change still lands
// on the local disk at once; object storage gets the newest copy at most this
// often, and again on shutdown.
var chatBlobDelay = 60 * time.Second

// chatEphemeralDelay holds presence, receipts, and similar last-seen stamps
// in memory. They still reach object storage on this timer and on shutdown.
var chatEphemeralDelay = 30 * time.Minute

// A failed upload is tried again after 1, 2, 4, 8 and then every 15 minutes.
var (
	chatBlobRetryBase = 60 * time.Second
	chatBlobRetryMax  = 15 * time.Minute
)

func (c *chatRoom) persist(ctx context.Context) {
	c.saveAndSchedule(ctx, chatBlobDelay)
}

// persistEphemeral writes presence and receipt changes to the local file now,
// and uploads the store to object storage only on the long timer.
func (c *chatRoom) persistEphemeral(ctx context.Context) {
	delay := chatEphemeralDelay
	if delay <= 0 {
		delay = chatBlobDelay
	}
	c.saveAndSchedule(ctx, delay)
}

func (c *chatRoom) saveAndSchedule(ctx context.Context, delay time.Duration) {
	c.saveMu.Lock()
	c.mu.Lock()
	body, err := json.Marshal(c.data)
	file := c.file
	blob := c.blob
	c.mu.Unlock()
	if err != nil {
		c.saveMu.Unlock()
		return
	}
	_ = os.WriteFile(file, body, 0o600)
	c.saveMu.Unlock()
	if blob == nil {
		return
	}
	if delay <= 0 {
		c.uploadStore(ctx)
		return
	}
	c.blobMu.Lock()
	c.armUploadLocked(delay)
	c.blobMu.Unlock()
}

// armUploadLocked plans one upload. A sooner deadline replaces a later one so
// a new message is not stuck behind a presence timer.
func (c *chatRoom) armUploadLocked(delay time.Duration) {
	due := time.Now().Add(delay)
	if c.blobTimer != nil {
		if !c.blobDue.IsZero() && !due.Before(c.blobDue) {
			return
		}
		c.blobTimer.Stop()
	}
	c.blobDue = due
	c.blobTimer = time.AfterFunc(delay, func() {
		c.blobMu.Lock()
		c.blobTimer = nil
		c.blobDue = time.Time{}
		c.blobMu.Unlock()
		c.uploadStore(context.Background())
	})
}

// flushStore uploads any batched change now. The server calls it when it
// stops so nothing waiting in the batch is lost.
func (c *chatRoom) flushStore(ctx context.Context) {
	c.blobMu.Lock()
	pending := c.blobTimer != nil && c.blobTimer.Stop()
	pending = pending || c.blobDirty
	c.blobTimer = nil
	c.blobDue = time.Time{}
	c.blobMu.Unlock()
	if pending {
		c.uploadStore(ctx)
	}
}

// uploadStore sends the newest chat store to object storage, unless it is
// byte-for-byte the copy that was sent last time.
func (c *chatRoom) uploadStore(ctx context.Context) {
	c.saveMu.Lock()
	defer c.saveMu.Unlock()
	c.mu.Lock()
	body, err := json.Marshal(c.data)
	blob := c.blob
	failed := c.blobFailed
	users := len(c.data.Users)
	installs := len(c.data.Installs)
	c.mu.Unlock()
	if err != nil || blob == nil {
		return
	}
	sum := sha256.Sum256(body)
	c.blobMu.Lock()
	same := sum == c.blobSum
	c.blobMu.Unlock()
	if same && !failed {
		return
	}
	if failed {
		checkCtx, cancel := context.WithTimeout(context.WithoutCancel(ctx), 8*time.Second)
		stored, getErr := blob.GetBytes(checkCtx, chatKey)
		cancel()
		if getErr != nil && !errors.Is(getErr, os.ErrNotExist) {
			delay := c.retryUploadLater()
			slog.Warn("chat storage still unreadable; save skipped", "err", getErr, "retry_in", delay.String())
			return
		}
		if getErr == nil {
			storedData := decodeChat(stored)
			if len(storedData.Users) > users || len(storedData.Installs) > installs {
				slog.Warn("chat storage has more accounts than memory; save skipped")
				return
			}
		}
		c.mu.Lock()
		c.blobFailed = false
		c.mu.Unlock()
	}
	saveCtx, cancel := context.WithTimeout(ctx, 8*time.Second)
	defer cancel()
	if err := blob.PutBytes(saveCtx, chatKey, body); err != nil {
		if !errors.Is(err, os.ErrNotExist) {
			delay := c.retryUploadLater()
			slog.Warn("chat persist failed", "err", err, "bytes", len(body), "retry_in", delay.String())
		}
		return
	}
	c.blobMu.Lock()
	c.blobSum = sum
	c.blobDirty = false
	c.blobRetry = 0
	c.blobMu.Unlock()
}

// retryUploadLater marks the store as still unsaved and plans one retry,
// waiting longer after each failure in a row. It returns the wait.
func (c *chatRoom) retryUploadLater() time.Duration {
	c.blobMu.Lock()
	defer c.blobMu.Unlock()
	c.blobDirty = true
	delay := chatBlobRetryBase
	for i := 0; i < c.blobRetry && delay < chatBlobRetryMax; i++ {
		delay *= 2
	}
	if delay > chatBlobRetryMax {
		delay = chatBlobRetryMax
	}
	c.blobRetry++
	if c.blobTimer == nil {
		c.armUploadLocked(delay)
	}
	return delay
}

func readChatFile(path string) chatData {
	body, err := os.ReadFile(path)
	if err != nil {
		return chatData{}
	}
	return decodeChat(body)
}

func decodeChat(body []byte) chatData {
	var data chatData
	if json.Unmarshal(body, &data) != nil {
		return chatData{}
	}
	return data
}

func newChatID(prefix string) string {
	var buf [12]byte
	if _, err := rand.Read(buf[:]); err != nil {
		return prefix + strconv.FormatInt(time.Now().UnixNano(), 16)
	}
	return prefix + hex.EncodeToString(buf[:])
}

func newChatToken() (string, string, error) {
	var buf [32]byte
	if _, err := rand.Read(buf[:]); err != nil {
		return "", "", err
	}
	plain := hex.EncodeToString(buf[:])
	sum := sha256.Sum256([]byte(plain))
	return plain, hex.EncodeToString(sum[:]), nil
}

func cleanAccount(phone, email, username string) (string, string, string, error) {
	var cleanPhone, cleanEmail string
	var err error
	if strings.TrimSpace(phone) != "" {
		cleanPhone, err = cleanChatPhone(phone)
		if err != nil {
			return "", "", "", err
		}
	}
	if strings.TrimSpace(email) != "" {
		cleanEmail, err = cleanChatEmail(email)
		if err != nil {
			return "", "", "", err
		}
	}
	if cleanPhone == "" && cleanEmail == "" {
		return "", "", "", chatRejected("Enter a phone number or an email.")
	}
	name, err := cleanChatUsername(username)
	if err != nil {
		return "", "", "", err
	}
	return cleanPhone, cleanEmail, name, nil
}

func cleanChatPhone(raw string) (string, error) {
	var b strings.Builder
	for _, r := range raw {
		if r >= '0' && r <= '9' {
			b.WriteRune(r)
		}
	}
	digits := b.String()
	if len(digits) < 8 || len(digits) > 15 {
		return "", chatRejected("Enter a phone number with the country code.")
	}
	return digits, nil
}

var chatEmailPattern = regexp.MustCompile(`^[a-z0-9._%+\-]+@[a-z0-9.\-]+\.[a-z]{2,}$`)

func cleanChatEmail(raw string) (string, error) {
	raw = strings.ToLower(strings.TrimSpace(raw))
	if len(raw) > 80 || !chatEmailPattern.MatchString(raw) {
		return "", chatRejected("Enter a valid email address.")
	}
	return raw, nil
}

var chatUsernamePattern = regexp.MustCompile(`^[a-z0-9_]{3,20}$`)

func cleanChatUsername(raw string) (string, error) {
	raw = strings.ToLower(strings.TrimSpace(strings.TrimPrefix(raw, "@")))
	if !chatUsernamePattern.MatchString(raw) {
		return "", chatRejected("Usernames are 3 to 20 letters, numbers, or underscores.")
	}
	switch raw {
	case "admin", "socialsave", "support", "help", "system":
		return "", chatRejected("That username is taken.")
	}
	return raw, nil
}

func cleanChatText(raw string) (string, error) {
	raw = strings.Join(strings.Fields(stripControls(raw)), " ")
	if raw == "" {
		return "", chatRejected("Write a message first.")
	}
	if utf8.RuneCountInString(raw) > chatTextMax {
		return "", chatRejected("That message is too long.")
	}
	return raw, nil
}

func stripControls(raw string) string {
	return strings.Map(func(r rune) rune {
		if r < 32 || r == 127 {
			return -1
		}
		return r
	}, raw)
}

var chatLinkPattern = regexp.MustCompile(`https?://[^\s<>"']+`)

func chatLinks(text string) []string {
	found := chatLinkPattern.FindAllString(text, 8)
	out := make([]string, 0, len(found))
	for _, raw := range found {
		raw = strings.TrimRight(raw, ".,);]}>'\"")
		if len(raw) > 300 || len(raw) < 12 {
			continue
		}
		out = append(out, raw)
		if len(out) == 3 {
			break
		}
	}
	return out
}

type chatClientError struct {
	message string
}

func (e *chatClientError) Error() string { return e.message }

func chatRejected(message string) error {
	return &chatClientError{message: message}
}

func (s *Server) chatRegister(w http.ResponseWriter, r *http.Request) {
	var body struct {
		Phone    string `json:"phone"`
		Email    string `json:"email"`
		Username string `json:"username"`
		Password string `json:"password"`
	}
	if err := json.NewDecoder(io.LimitReader(r.Body, 8192)).Decode(&body); err != nil {
		writeChatError(w, http.StatusBadRequest, "Enter a phone number or an email, and a username.")
		return
	}
	user, token, err := s.chat.register(r.Context(), clientIP(r), body.Phone, body.Email, body.Username, body.Password)
	if err != nil {
		writeChatFailure(w, err)
		return
	}
	payload := map[string]any{
		"success": true,
		"token":   token,
		"user":    chatPublicUser(user, true),
	}
	if user.RecoveryPlain != "" {
		payload["recovery"] = user.RecoveryPlain
	}
	writeJSON(w, http.StatusOK, payload)
}

func (s *Server) chatMe(w http.ResponseWriter, r *http.Request) {
	user, ok := s.chatActor(w, r)
	if !ok {
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"success":     true,
		"user":        chatPublicUser(user, true),
		"hasRecovery": s.chat.hasRecovery(r.Context(), user.ID),
	})
}

func (s *Server) chatPhotoPost(w http.ResponseWriter, r *http.Request) {
	user, ok := s.chatActor(w, r)
	if !ok {
		return
	}
	body, err := io.ReadAll(io.LimitReader(r.Body, chatPhotoMax+1))
	if err != nil {
		writeChatError(w, http.StatusBadRequest, "Choose a photo.")
		return
	}
	rev, err := s.chat.setPhoto(r.Context(), user.ID, body)
	if err != nil {
		writeChatFailure(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"success": true, "photoRev": rev})
}

func (s *Server) chatPhotoGet(w http.ResponseWriter, r *http.Request) {
	user, ok := s.chatActor(w, r)
	if !ok {
		return
	}
	body, contentType, err := s.chat.photo(r.Context(), user.ID, r.URL.Query().Get("username"))
	if wroteChatOffload(w, r, err) {
		return
	}
	if err != nil {
		writeChatFailure(w, err)
		return
	}
	writeChatBytes(w, contentType, body)
}

func chatPublicUser(user chatUser, withContact bool) map[string]any {
	out := map[string]any{
		"id":       user.ID,
		"username": user.Username,
		"photoRev": user.PhotoRev,
	}
	if withContact {
		out["phone"] = user.Phone
		out["email"] = user.Email
		out["privacy"] = user.Privacy
		if role := chatRole(user); role != "" {
			out["role"] = role
			out["permissions"] = chatPermissionList(user)
		}
	}
	return out
}

func (s *Server) chatLookup(w http.ResponseWriter, r *http.Request) {
	if _, ok := s.chatActor(w, r); !ok {
		return
	}
	name, found := s.chat.lookup(r.Context(), r.URL.Query().Get("username"))
	writeJSON(w, http.StatusOK, map[string]any{"success": true, "found": found, "username": name})
}

func (s *Server) chatThreads(w http.ResponseWriter, r *http.Request) {
	user, ok := s.chatActor(w, r)
	if !ok {
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{
		"success": true,
		"threads": s.chat.inbox(r.Context(), user.ID),
	})
}

func (s *Server) chatOpen(w http.ResponseWriter, r *http.Request) {
	user, ok := s.chatActor(w, r)
	if !ok {
		return
	}
	var body struct {
		Username string  `json:"username"`
		Name     *string `json:"name"`
	}
	if err := json.NewDecoder(io.LimitReader(r.Body, 4096)).Decode(&body); err != nil {
		writeChatError(w, http.StatusBadRequest, "Enter a username.")
		return
	}
	thread, name, seen, err := s.chat.open(r.Context(), user.ID, body.Username, body.Name)
	if err != nil {
		writeChatFailure(w, err)
		return
	}
	lastSeen, online, photoRev := s.chat.presence(r.Context(), name)
	payload := map[string]any{
		"success":  true,
		"id":       thread.ID,
		"username": name,
	}
	if seen != "" {
		payload["name"] = seen
	}
	if lastSeen > 0 {
		payload["lastSeen"] = lastSeen
	}
	if online {
		payload["online"] = true
	}
	if photoRev > 0 {
		payload["photoRev"] = photoRev
	}
	writeJSON(w, http.StatusOK, payload)
}

func (s *Server) chatThreadList(w http.ResponseWriter, r *http.Request) {
	user, ok := s.chatActor(w, r)
	if !ok {
		return
	}
	after, _ := strconv.ParseInt(r.URL.Query().Get("after"), 10, 64)
	if after < 0 {
		after = 0
	}
	sinceMs, _ := strconv.ParseInt(r.URL.Query().Get("since"), 10, 64)
	if sinceMs < 0 {
		sinceMs = 0
	}
	sync, err := s.chat.since(r.Context(), user.ID, chi.URLParam(r, "id"), after, sinceMs)
	if err != nil {
		writeChatFailure(w, err)
		return
	}
	peer := sync.Peer
	peerJSON := map[string]any{
		"delivered": peer.Delivered,
		"read":      peer.Read,
	}
	if peer.LastSeen > 0 {
		peerJSON["lastSeen"] = peer.LastSeen
	}
	if peer.Online {
		peerJSON["online"] = true
	}
	if peer.PhotoRev > 0 {
		peerJSON["photoRev"] = peer.PhotoRev
	}
	if peer.Name != "" {
		peerJSON["name"] = peer.Name
	}
	if peer.Blocked {
		peerJSON["blocked"] = true
	}
	if peer.Request {
		peerJSON["request"] = true
	}
	if peer.Group {
		peerJSON["group"] = true
		peerJSON["members"] = peer.Members
		if peer.About != "" {
			peerJSON["about"] = peer.About
		}
		if peer.Rules != "" {
			peerJSON["rules"] = peer.Rules
		}
		if peer.Announce {
			peerJSON["announce"] = true
		}
		if peer.OwnerName != "" {
			peerJSON["ownerName"] = peer.OwnerName
		}
		if len(peer.AdminNames) > 0 {
			peerJSON["admins"] = peer.AdminNames
		}
		if peer.InviteExp > 0 {
			peerJSON["inviteExp"] = peer.InviteExp
		}
	}
	if peer.Vanish > 0 {
		peerJSON["vanish"] = peer.Vanish
	}
	payload := map[string]any{
		"success":  true,
		"messages": sync.Messages,
		"peer":     peerJSON,
		"pinned":   nonNilIDs(sync.Pinned),
		"lastId":   max(peer.LastID, 0),
	}
	if len(sync.Removed) > 0 {
		payload["removed"] = sync.Removed
	}
	if len(sync.Updates) > 0 {
		payload["updates"] = sync.Updates
	}
	writeJSON(w, http.StatusOK, payload)
}

func (s *Server) chatThreadUnsend(w http.ResponseWriter, r *http.Request) {
	user, ok := s.chatActor(w, r)
	if !ok {
		return
	}
	var body struct {
		ID int64 `json:"id"`
	}
	if err := json.NewDecoder(io.LimitReader(r.Body, 256)).Decode(&body); err != nil {
		writeChatError(w, http.StatusBadRequest, "That message was not found.")
		return
	}
	if err := s.chat.unsend(r.Context(), user, chi.URLParam(r, "id"), body.ID); err != nil {
		writeChatFailure(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"success": true})
}

func (s *Server) chatThreadVoice(w http.ResponseWriter, r *http.Request) {
	user, ok := s.chatActor(w, r)
	if !ok {
		return
	}
	ms, _ := strconv.Atoi(r.Header.Get("X-Voice-Ms"))
	body, err := io.ReadAll(io.LimitReader(r.Body, chatVoiceMax+1))
	if err != nil {
		writeChatError(w, http.StatusBadRequest, "That voice note could not be sent.")
		return
	}
	item, err := s.chat.postVoice(r.Context(), user, chi.URLParam(r, "id"), body, ms, r.Header.Get("X-Voice-Levels"), chatHeaderReply(r))
	if err != nil {
		writeChatFailure(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"success": true, "message": item})
}

func (s *Server) chatVoiceGet(w http.ResponseWriter, r *http.Request) {
	user, ok := s.chatActor(w, r)
	if !ok {
		return
	}
	body, contentType, err := s.chat.voiceFor(r.Context(), user.ID, chi.URLParam(r, "id"))
	if wroteChatOffload(w, r, err) {
		return
	}
	if err != nil {
		writeChatFailure(w, err)
		return
	}
	writeChatBytes(w, contentType, body)
}

func (s *Server) chatThreadRead(w http.ResponseWriter, r *http.Request) {
	user, ok := s.chatActor(w, r)
	if !ok {
		return
	}
	var body struct {
		ID int64 `json:"id"`
	}
	if err := json.NewDecoder(io.LimitReader(r.Body, 256)).Decode(&body); err != nil && !errors.Is(err, io.EOF) {
		writeChatError(w, http.StatusBadRequest, "That chat was not found.")
		return
	}
	if err := s.chat.markRead(r.Context(), user.ID, chi.URLParam(r, "id"), body.ID); err != nil {
		writeChatFailure(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"success": true})
}

func (s *Server) chatThreadPhoto(w http.ResponseWriter, r *http.Request) {
	user, ok := s.chatActor(w, r)
	if !ok {
		return
	}
	body, err := io.ReadAll(io.LimitReader(r.Body, chatPhotoMax+1))
	if err != nil {
		writeChatError(w, http.StatusBadRequest, "That photo could not be sent.")
		return
	}
	threadID := chi.URLParam(r, "id")
	item, err := s.chat.postPhoto(r.Context(), user, threadID, body, chatHeaderCaption(r), chatHeaderReply(r))
	if err != nil {
		writeChatFailure(w, err)
		return
	}
	held := !s.chat.relayPhoto(user.ID, threadID, item.Photo, body)
	writeJSON(w, http.StatusOK, map[string]any{"success": true, "message": item, "held": held})
}

func (s *Server) chatImageGet(w http.ResponseWriter, r *http.Request) {
	user, ok := s.chatActor(w, r)
	if !ok {
		return
	}
	body, contentType, err := s.chat.imageFor(r.Context(), user.ID, chi.URLParam(r, "id"))
	if wroteChatOffload(w, r, err) {
		return
	}
	if err != nil {
		writeChatFailure(w, err)
		return
	}
	writeChatBytes(w, contentType, body)
}

func chatHeaderReply(r *http.Request) int64 {
	id, _ := strconv.ParseInt(strings.TrimSpace(r.Header.Get("X-Reply-Id")), 10, 64)
	if id < 0 {
		return 0
	}
	return id
}

func chatHeaderCaption(r *http.Request) string {
	raw := strings.TrimSpace(r.Header.Get("X-Chat-Caption"))
	if raw == "" {
		return ""
	}
	decoded, err := url.QueryUnescape(raw)
	if err != nil {
		return raw
	}
	return decoded
}

func (s *Server) chatThreadPost(w http.ResponseWriter, r *http.Request) {
	user, ok := s.chatActor(w, r)
	if !ok {
		return
	}
	var body chatPostBody
	if err := json.NewDecoder(io.LimitReader(r.Body, 8192)).Decode(&body); err != nil {
		writeChatError(w, http.StatusBadRequest, "Write a message first.")
		return
	}
	item, err := s.chat.postRich(r.Context(), user, chi.URLParam(r, "id"), body)
	if err != nil {
		writeChatFailure(w, err)
		return
	}
	writeJSON(w, http.StatusOK, map[string]any{"success": true, "message": item})
}

func (s *Server) chatActor(w http.ResponseWriter, r *http.Request) (chatUser, bool) {
	user, ok := s.chat.userByToken(r.Context(), r.Header.Get(chatTokenHeader))
	if !ok {
		writeChatError(w, http.StatusUnauthorized, "Sign in with your phone or email and username to use chat.")
		return chatUser{}, false
	}
	return user, true
}

func writeChatFailure(w http.ResponseWriter, err error) {
	if errors.Is(err, os.ErrNotExist) {
		writeChatError(w, http.StatusNotFound, "That file was not found.")
		return
	}
	var rejected *chatClientError
	if errors.As(err, &rejected) {
		writeChatError(w, http.StatusBadRequest, rejected.message)
		return
	}
	writeError(w, err)
}

func writeChatBytes(w http.ResponseWriter, contentType string, body []byte) {
	w.Header().Set("Content-Type", contentType)
	w.Header().Set("Cache-Control", "private, max-age=86400")
	w.WriteHeader(http.StatusOK)
	_, _ = w.Write(body)
}

// wroteChatOffload sends the phone to Cloudflare and writes no file bytes.
func wroteChatOffload(w http.ResponseWriter, r *http.Request, err error) bool {
	var hop *chatOffload
	if !errors.As(err, &hop) || hop == nil || hop.link == "" {
		return false
	}
	w.Header().Set("Cache-Control", "private, no-store")
	http.Redirect(w, r, hop.link, http.StatusTemporaryRedirect)
	return true
}

func writeChatError(w http.ResponseWriter, status int, message string) {
	writeJSON(w, status, models.ErrorResponse{
		Success: false,
		Error:   models.ErrorBody{Code: "bad_request", Message: message},
	})
}

// chatVoiceLevels keeps a voice note's waveform only when it is the compact
// form the app sends: up to 64 digits, each 0-9. Anything else is dropped so
// a bad header can never break the message.
func chatVoiceLevels(raw string) string {
	raw = strings.TrimSpace(raw)
	if raw == "" || len(raw) > 64 {
		return ""
	}
	for _, r := range raw {
		if r < '0' || r > '9' {
			return ""
		}
	}
	return raw
}
