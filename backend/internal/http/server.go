// Package server is the Chi HTTP API. Routes match the Flutter client.
package server

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"log/slog"
	"net"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"time"

	"github.com/go-chi/chi/v5"
	"github.com/go-chi/chi/v5/middleware"
	"github.com/go-chi/cors"

	"github.com/aviation256444-boop/socialsave/backend/internal/auth"
	"github.com/aviation256444-boop/socialsave/backend/internal/config"
	"github.com/aviation256444-boop/socialsave/backend/internal/errs"
	"github.com/aviation256444-boop/socialsave/backend/internal/jobs"
	"github.com/aviation256444-boop/socialsave/backend/internal/models"
	"github.com/aviation256444-boop/socialsave/backend/internal/providers"
	"github.com/aviation256444-boop/socialsave/backend/internal/security"
	"github.com/aviation256444-boop/socialsave/backend/internal/storage"
	"github.com/aviation256444-boop/socialsave/backend/internal/tokens"
)

const healthVersion = "meta-audio-1"

// Server serves the SocialSave API.
type Server struct {
	Config    config.Config
	Tokens    *tokens.Service
	Jobs      *jobs.Store
	Registry  *providers.Registry
	Validator *security.Validator
	Objects   storage.Uploader
	upstream  *http.Client
	plays     sync.Map
	preparing sync.Map
	limiter   *rateLimiter
	pairs     pairStore
	relay     *relayStore
	chat      *chatRoom
	ice       *iceSource
}

// New wires the handlers. jobs may be nil and will be created from config.
func New(cfg config.Config, validator *security.Validator, store *jobs.Store) *Server {
	if validator == nil {
		validator = security.NewValidator()
	}
	if store == nil {
		store = jobs.NewStore(cfg.JobTTL)
	}
	upstream := &http.Client{
		Transport: &http.Transport{
			Proxy:                 nil,
			DialContext:           validator.DialContext,
			DisableCompression:    true,
			ForceAttemptHTTP2:     true,
			MaxIdleConns:          32,
			MaxIdleConnsPerHost:   8,
			IdleConnTimeout:       90 * time.Second,
			ResponseHeaderTimeout: 25 * time.Second,
			TLSHandshakeTimeout:   10 * time.Second,
		},
		CheckRedirect: func(req *http.Request, via []*http.Request) error {
			if len(via) >= 3 {
				return errs.PrivateVideo("")
			}
			_, err := validator.Validate(req.Context(), req.URL.String())
			return err
		},
	}
	s := &Server{
		Config:    cfg,
		Tokens:    tokens.New(cfg.SecretKey, cfg.TokenTTL),
		Jobs:      store,
		Registry:  providers.NewRegistry(cfg, validator),
		Validator: validator,
		Objects:   storage.NewFromConfig(cfg),
		upstream:  upstream,
		relay:     newRelayStore(""),
		limiter: &rateLimiter{
			analyze:  cfg.AnalyzeRateLimit,
			download: cfg.DownloadRateLimit,
			hits:     map[string][]time.Time{},
		},
	}
	s.chat = newChatRoom(s.Objects)
	s.ice = newIceSourceFromEnv()
	return s
}

// Flush saves anything still waiting to be written to object storage. Call it
// when the server stops.
func (s *Server) Flush(ctx context.Context) {
	if s.chat != nil {
		s.chat.flushStore(ctx)
	}
}

// Router is the public HTTP handler.
func (s *Server) Router() http.Handler {
	r := chi.NewRouter()
	r.Use(s.securityHeaders)
	r.Use(middleware.Recoverer)
	r.Use(cors.Handler(cors.Options{
		AllowedOrigins: []string{"*"},
		AllowedMethods: []string{http.MethodGet, http.MethodPost, http.MethodOptions},
		AllowedHeaders: []string{"Authorization", "Content-Type", "X-API-Key", "X-Chat-Token", "X-Voice-Ms", "X-Voice-Levels", "X-Reply-Id", "X-Chat-Caption", "X-Chat-File-Name", "X-Chat-Clip"},
		MaxAge:         300,
	}))
	r.Use(s.limit)
	// JSON and web pages shrink to a fraction of their size when gzipped.
	// Phones and browsers unpack it on their own; media is left as it is.
	r.Use(middleware.Compress(5, "application/json", "text/html", "text/css", "text/plain", "text/javascript", "application/javascript", "image/svg+xml"))
	r.Get("/health", s.health)
	r.Route("/api/v1", func(r chi.Router) {
		r.With(s.requireKey).Get("/platforms", s.platforms)
		r.With(s.requireKey).Post("/analyze", s.analyze)
		r.With(s.requireKey).Post("/download", s.download)
		r.With(s.requireKey).Post("/playlist", s.playlist)
		r.With(s.requireKey).Post("/summarize", s.summarize)
		r.With(s.requireKey).Post("/pair", s.createPair)
		r.With(s.requireKey).Post("/chat/register", s.chatRegister)
		r.With(s.requireKey).Get("/chat/me", s.chatMe)
		r.With(s.requireKey).Get("/chat/admin/users", s.chatAdminUsers)
		r.With(s.requireKey).Post("/chat/admin/disable", s.chatAdminDisable)
		r.With(s.requireKey).Post("/chat/admin/sessions/end", s.chatAdminSessionEnd)
		r.With(s.requireKey).Post("/chat/admin/sessions/all", s.chatAdminSessionsAll)
		r.With(s.requireKey).Post("/chat/admin/role", s.chatAdminRole)
		r.With(s.requireKey).Post("/chat/admin/reports/dismiss", s.chatAdminReportDismiss)
		r.With(s.requireKey).Get("/chat/admin/messages", s.chatAdminMessages)
		r.With(s.requireKey).Post("/chat/admin/messages/remove", s.chatAdminMessageRemove)
		r.With(s.requireKey).Post("/app/opened", s.appOpened)
		r.With(s.requireKey).Post("/chat/saved", s.chatSaved)
		r.With(s.requireKey).Post("/chat/logout", s.chatLogout)
		r.With(s.requireKey).Post("/chat/privacy", s.chatPrivacyPut)
		r.With(s.requireKey).Get("/chat/status", s.chatStatusList)
		r.With(s.requireKey).Post("/chat/status", s.chatStatusPut)
		r.With(s.requireKey).Post("/chat/status/image", s.chatStatusImagePut)
		r.With(s.requireKey).Get("/chat/status/{id}/image", s.chatStatusImageGet)
		r.With(s.requireKey).Post("/chat/status/{id}/view", s.chatStatusView)
		r.With(s.requireKey).Post("/chat/status/{id}/delete", s.chatStatusDelete)
		r.With(s.requireKey).Post("/chat/groups/{id}/admins", s.chatGroupAdmin)
		r.With(s.requireKey).Post("/chat/groups/{id}/remove", s.chatGroupRemove)
		r.With(s.requireKey).Post("/chat/groups/{id}/transfer", s.chatGroupTransfer)
		r.With(s.requireKey).Post("/chat/groups/{id}/invite", s.chatGroupInvite)
		r.With(s.requireKey).Post("/chat/groups/{id}/info", s.chatGroupInfo)
		r.With(s.requireKey).Post("/chat/threads/{id}/poll", s.chatPollVote)
		r.With(s.requireKey).Post("/chat/threads/{id}/schedule", s.chatSchedulePut)
		r.With(s.requireKey).Get("/chat/schedules", s.chatScheduleList)
		r.With(s.requireKey).Post("/chat/schedules/cancel", s.chatScheduleCancel)
		r.With(s.requireKey).Post("/chat/schedules/edit", s.chatScheduleEdit)
		r.With(s.requireKey).Post("/chat/stars", s.chatStarPut)
		r.With(s.requireKey).Get("/chat/stars", s.chatStarList)
		r.With(s.requireKey).Post("/chat/labels", s.chatLabelPut)
		r.With(s.requireKey).Get("/chat/labels", s.chatLabelList)
		r.With(s.requireKey).Post("/chat/threads/{id}/timer", s.chatTimerPut)
		r.With(s.requireKey).Post("/chat/threads/{id}/accept", s.chatAccept)
		r.With(s.requireKey).Post("/chat/report", s.chatReportPut)
		r.With(s.requireKey).Post("/chat/recovery", s.chatRecoveryRotate)
		r.With(s.requireKey).Post("/chat/recover", s.chatRecover)
		r.With(s.requireKey).Get("/chat/sessions", s.chatSessionList)
		r.With(s.requireKey).Post("/chat/sessions/end", s.chatSessionEnd)
		r.With(s.requireKey).Post("/chat/sessions/others", s.chatSessionOthers)
		r.With(s.requireKey).Post("/chat/sessions/touch", s.chatSessionTouch)
		r.With(s.requireKey).Get("/chat/calls", s.chatCallList)
		r.With(s.requireKey).Get("/chat/calls/ice", s.chatCallIce)
		r.With(s.requireKey).Post("/chat/calls", s.chatCallInvite)
		r.With(s.requireKey).Post("/chat/calls/{id}/answer", s.chatCallAnswer)
		r.With(s.requireKey).Post("/chat/calls/{id}/end", s.chatCallEnd)
		r.With(s.requireKey).Post("/chat/block", s.chatBlock)
		r.With(s.requireKey).Post("/chat/groups", s.chatGroupCreate)
		r.With(s.requireKey).Post("/chat/groups/join", s.chatGroupJoin)
		r.With(s.requireKey).Get("/chat/groups/{id}", s.chatGroupGet)
		r.With(s.requireKey).Post("/chat/groups/{id}/members", s.chatGroupAdd)
		r.With(s.requireKey).Post("/chat/groups/{id}/name", s.chatGroupName)
		r.With(s.requireKey).Post("/chat/groups/{id}/leave", s.chatGroupLeave)
		r.With(s.requireKey).Post("/chat/photo", s.chatPhotoPost)
		r.With(s.requireKey).Get("/chat/photo", s.chatPhotoGet)
		r.With(s.requireKey).Get("/chat/lookup", s.chatLookup)
		r.With(s.requireKey).Get("/chat/voice/{id}", s.chatVoiceGet)
		r.With(s.requireKey).Get("/chat/threads", s.chatThreads)
		r.With(s.requireKey).Post("/chat/threads", s.chatOpen)
		r.With(s.requireKey).Get("/chat/threads/{id}", s.chatThreadList)
		r.With(s.requireKey).Post("/chat/threads/{id}", s.chatThreadPost)
		r.With(s.requireKey).Post("/chat/threads/{id}/read", s.chatThreadRead)
		r.With(s.requireKey).Post("/chat/threads/{id}/unsend", s.chatThreadUnsend)
		r.With(s.requireKey).Post("/chat/threads/{id}/react", s.chatThreadReact)
		r.With(s.requireKey).Post("/chat/threads/{id}/edit", s.chatThreadEdit)
		r.With(s.requireKey).Post("/chat/threads/{id}/pin", s.chatThreadPin)
		r.With(s.requireKey).Get("/chat/threads/{id}/info", s.chatThreadInfo)
		r.With(s.requireKey).Post("/chat/threads/{id}/voice", s.chatThreadVoice)
		r.With(s.requireKey).Post("/chat/threads/{id}/song", s.chatThreadSong)
		r.With(s.requireKey).Get("/chat/songs/{id}", s.chatSongGet)
		r.With(s.requireKey).Post("/chat/threads/{id}/photo", s.chatThreadPhoto)
		r.With(s.requireKey).Get("/chat/images/{id}", s.chatImageGet)
		r.With(s.requireKey).Post("/chat/threads/{id}/list-pin", s.chatThreadListPin)
		r.With(s.requireKey).Post("/chat/threads/{id}/unread", s.chatThreadMarkUnread)
		r.With(s.requireKey).Get("/chat/search", s.chatSearch)
		r.With(s.requireKey).Post("/chat/threads/{id}/file", s.chatThreadFile)
		r.With(s.requireKey).Get("/chat/files/{id}", s.chatFileGet)
		r.Get("/pair/{code}", s.readPair)
		r.Get("/download/{job_id}", s.jobStatus)
		r.Get("/files/{token}", s.file)
	})
	// Web "nearby share": upload a file, get a code, download it elsewhere.
	r.Post("/relay", s.relayUpload)
	r.Get("/relay/{code}", s.relayInfo)
	r.Get("/relay/{code}/file", s.relayFile)
	r.Head("/relay/{code}/file", s.relayFile)
	r.NotFound(s.serveWeb)
	return s.withChatLive(r)
}

// withChatLive serves the socket on the raw writer. The other middleware wraps
// the response, and that wrapper cannot be upgraded.
func (s *Server) withChatLive(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/api/v1/chat/live" && r.Method == http.MethodGet {
			s.chatLive(w, r)
			return
		}
		next.ServeHTTP(w, r)
	})
}

func (s *Server) serveWeb(w http.ResponseWriter, r *http.Request) {
	root := strings.TrimSpace(s.Config.WebRoot)
	if root == "" || r.Method != http.MethodGet && r.Method != http.MethodHead {
		writeError(w, errs.UnsupportedPlatform())
		return
	}
	clean := filepath.Clean("/" + r.URL.Path)
	target := filepath.Join(root, clean)
	rel, err := filepath.Rel(root, target)
	if err != nil || strings.HasPrefix(rel, "..") {
		writeError(w, errs.UnsupportedPlatform())
		return
	}
	info, err := os.Stat(target)
	if err == nil && !info.IsDir() {
		serveWebFile(w, r, target, filepath.ToSlash(rel))
		return
	}
	index := filepath.Join(root, "index.html")
	if _, err := os.Stat(index); err != nil {
		writeError(w, errs.UnsupportedPlatform())
		return
	}
	serveWebFile(w, r, index, "index.html")
}

func (s *Server) health(w http.ResponseWriter, _ *http.Request) {
	writeJSON(w, http.StatusOK, models.HealthResponse{Status: "ok", Version: healthVersion})
}

func (s *Server) platforms(w http.ResponseWriter, _ *http.Request) {
	items := make([]models.PlatformStatus, 0, 8)
	for _, provider := range s.Registry.All() {
		enabled := s.Registry.Enabled(provider)
		notes := provider.Notes()
		var note *string
		if notes != "" {
			note = &notes
		}
		items = append(items, models.PlatformStatus{
			ID:               provider.ID(),
			Enabled:          enabled,
			SupportsMetadata: provider.SupportsMetadata(),
			SupportsDownload: provider.SupportsDownload() && enabled,
			Notes:            note,
		})
	}
	writeJSON(w, http.StatusOK, models.PlatformsResponse{Success: true, Platforms: items})
}

// refuseHostedDownload stops the Render API from running yt-dlp or serving
// video files. The Windows bundled engine sets LOCAL_ENGINE=1 and skips this.
func (s *Server) refuseHostedDownload(w http.ResponseWriter, r *http.Request) bool {
	if s.Config.LocalEngine {
		return false
	}
	writeError(w, errs.HostedDownloadsDisabled(r.Header.Get("X-SocialSave-Version")))
	return true
}

func (s *Server) analyze(w http.ResponseWriter, r *http.Request) {
	if s.refuseHostedDownload(w, r) {
		return
	}
	var body models.AnalyzeRequest
	if err := readJSON(w, r, &body); err != nil {
		writeError(w, err)
		return
	}
	if len(strings.TrimSpace(body.URL)) < 8 || len(body.URL) > 2048 {
		writeError(w, errs.InvalidURL("That URL is not valid."))
		return
	}
	raw, err := s.Validator.Validate(r.Context(), body.URL)
	if err != nil {
		writeError(w, err)
		return
	}
	provider, err := s.Registry.Resolve(raw)
	if err != nil {
		writeError(w, err)
		return
	}
	meta, err := provider.Analyze(r.Context(), raw)
	if err != nil {
		slog.Info("analyze failed", "platform", provider.ID(), "message", err.Error())
		writeError(w, err)
		return
	}
	if meta.Formats == nil {
		meta.Formats = []models.MediaFormat{}
	}
	writeJSON(w, http.StatusOK, models.AnalyzeResponse{
		Success:                  true,
		Platform:                 meta.Platform,
		Title:                    meta.Title,
		Thumbnail:                meta.Thumbnail,
		Duration:                 meta.Duration,
		Author:                   meta.Author,
		URL:                      meta.SourceURL,
		Formats:                  meta.Formats,
		CanDownload:              meta.CanDownload,
		DownloadRestrictedReason: meta.DownloadRestrictedReason,
	})
}

func (s *Server) download(w http.ResponseWriter, r *http.Request) {
	if s.refuseHostedDownload(w, r) {
		return
	}
	var body models.DownloadRequest
	if err := readJSON(w, r, &body); err != nil {
		writeError(w, err)
		return
	}
	if len(strings.TrimSpace(body.URL)) < 8 || len(body.URL) > 2048 {
		writeError(w, errs.InvalidURL("That URL is not valid."))
		return
	}
	formatID := strings.TrimSpace(body.FormatID)
	if formatID == "" || len(formatID) > 64 {
		writeError(w, errs.UnsupportedFormat())
		return
	}
	raw, err := s.Validator.Validate(r.Context(), body.URL)
	if err != nil {
		writeError(w, err)
		return
	}
	provider, err := s.Registry.Resolve(raw)
	if err != nil {
		writeError(w, err)
		return
	}
	if !provider.SupportsDownload() {
		writeError(w, errs.DownloadNotPermitted())
		return
	}
	handle, err := provider.CreateDownload(r.Context(), raw, formatID)
	if err != nil {
		writeError(w, err)
		return
	}
	base := publicBase(r, s.Config)
	if handle.Stream {
		s.beginPlay(w, raw, base)
		return
	}
	if handle.Filesize != nil && *handle.Filesize > s.Config.MaxDownloadBytes {
		writeError(w, errs.FileTooLarge(s.Config.MaxDownloadBytes))
		return
	}
	if handle.PrepareLocally {
		s.beginPrepare(w, raw, handle, base)
		return
	}
	if handle.UpstreamURL == "" {
		writeError(w, errs.DownloadNotPermitted())
		return
	}
	if _, err := s.Validator.Validate(r.Context(), handle.UpstreamURL); err != nil {
		writeError(w, err)
		return
	}
	token, err := s.Tokens.IssueRemote(handle.UpstreamURL, handle.MimeType, handle.FileName, s.Config.MaxDownloadBytes, handle.Headers, handle.Filesize, false)
	if err != nil {
		writeError(w, errs.PlatformUnavailable(""))
		return
	}
	expires := time.Now().UTC().Add(s.Config.TokenTTL).Format(time.RFC3339)
	id := token
	if len(id) > 12 {
		id = id[:12]
	}
	host := "unknown"
	if parsed, err := url.Parse(handle.UpstreamURL); err == nil && parsed.Hostname() != "" {
		host = parsed.Hostname()
	}
	slog.Info("download delivery=redirect", "host", host, "size", handle.Filesize, "render_bytes", 0)
	mime := handle.MimeType
	name := handle.FileName
	direct := handle.UpstreamURL
	response := models.DownloadResponse{
		Success:        true,
		DownloadURL:    base + "/api/v1/files/" + token,
		ID:             &id,
		State:          "ready",
		ExpiresAt:      &expires,
		MimeType:       &mime,
		Filesize:       handle.Filesize,
		FileName:       &name,
		RequestHeaders: handle.Headers,
		DirectURL:      &direct,
	}
	if handle.AudioURL != "" {
		audio := handle.AudioURL
		response.AudioURL = &audio
	}
	writeJSON(w, http.StatusOK, response)
}

func (s *Server) beginPrepare(w http.ResponseWriter, raw string, handle providers.Handle, base string) {
	key := raw + "\n" + handle.FormatID
	if existing, ok := s.preparing.Load(key); ok {
		if job, found := s.Jobs.Get(existing.(string)); found && (job.State == "processing" || job.State == "ready") {
			slog.Info("download delivery=prepare_local", "job", job.ID[:8], "duplicate", true, "state", job.State)
			s.writePrepare(w, job, handle)
			return
		}
	}
	job := s.Jobs.Create()
	s.preparing.Store(key, job.ID)
	slog.Info("download delivery=prepare_local", "job", job.ID[:8], "size", handle.Filesize)
	go func() {
		defer s.preparing.Delete(key)
		s.prepare(job.ID, raw, handle.FormatID, base)
	}()
	s.writePrepare(w, job, handle)
}

func (s *Server) writePrepare(w http.ResponseWriter, job jobs.Job, handle providers.Handle) {
	mime := firstNonEmpty(job.MimeType, handle.MimeType, "video/mp4")
	name := firstNonEmpty(job.FileName, handle.FileName, "video.mp4")
	id := job.ID
	response := models.DownloadResponse{
		Success:     true,
		DownloadURL: job.DownloadURL,
		ID:          &id,
		State:       job.State,
		MimeType:    &mime,
		FileName:    &name,
		Filesize:    job.Filesize,
	}
	if response.State == "" {
		response.State = "processing"
	}
	writeJSON(w, http.StatusOK, response)
}

func (s *Server) jobStatus(w http.ResponseWriter, r *http.Request) {
	if s.refuseHostedDownload(w, r) {
		return
	}
	job, ok := s.Jobs.Get(chi.URLParam(r, "job_id"))
	if !ok {
		writeError(w, errs.Unauthorized())
		return
	}
	body := models.JobStatusResponse{
		Success:     true,
		ID:          job.ID,
		State:       job.State,
		DownloadURL: job.DownloadURL,
		Progress:    job.Progress,
		Filesize:    job.Filesize,
		FileName:    job.FileName,
		Downloaded:  job.Downloaded,
		Total:       job.Total,
		Speed:       job.Speed,
		Phase:       job.Phase,
	}
	if externalDownload(job.DownloadURL, r.Host) {
		direct := job.DownloadURL
		body.DirectURL = &direct
	}
	if job.ErrorCode != "" {
		body.Error = &models.ErrorBody{Code: job.ErrorCode, Message: job.ErrorMessage}
	}
	writeJSON(w, http.StatusOK, body)
}

type byteCounter struct {
	http.ResponseWriter
	n int64
}

func (c *byteCounter) Write(p []byte) (int, error) {
	n, err := c.ResponseWriter.Write(p)
	c.n += int64(n)
	return n, err
}

func externalDownload(rawURL, requestHost string) bool {
	parsed, err := url.Parse(rawURL)
	if err != nil || parsed.Host == "" {
		return false
	}
	if parsed.Scheme != "http" && parsed.Scheme != "https" {
		return false
	}
	host := strings.ToLower(parsed.Hostname())
	return host != strings.ToLower(requestHost) && !isHostedAPIHost(host)
}

func (s *Server) file(w http.ResponseWriter, r *http.Request) {
	if s.refuseHostedDownload(w, r) {
		return
	}
	claims, err := s.Tokens.Parse(chi.URLParam(r, "token"))
	if err != nil {
		writeError(w, err)
		return
	}
	if claims.Stream != "" {
		s.servePlay(w, r, claims.Stream)
		return
	}
	if claims.Job != "" {
		s.serveJob(w, r, claims)
		return
	}
	if claims.URL == "" {
		writeError(w, errs.Unauthorized())
		return
	}
	if _, err := s.Validator.Validate(r.Context(), claims.URL); err != nil {
		writeError(w, err)
		return
	}
	if claims.Size != nil && *claims.Size > s.Config.MaxDownloadBytes {
		writeError(w, errs.FileTooLarge(s.Config.MaxDownloadBytes))
		return
	}
	host := "unknown"
	if parsed, parseErr := url.Parse(claims.URL); parseErr == nil && parsed.Hostname() != "" {
		host = parsed.Hostname()
	}
	var size int64
	if claims.Size != nil {
		size = *claims.Size
	}
	slog.Info("download delivery=redirect", "host", host, "size", size, "render_bytes", 0, "range", r.Header.Get("Range"))
	http.Redirect(w, r, claims.URL, http.StatusTemporaryRedirect)
}

func (s *Server) serveJob(w http.ResponseWriter, r *http.Request, claims tokens.Claims) {
	job, ok := s.Jobs.Get(claims.Job)
	if !ok || job.FilePath == "" || !s.Jobs.Contains(job.FilePath) {
		writeError(w, errs.Unauthorized())
		return
	}
	if !s.preparedProxyAllowed() {
		s.Jobs.Pop(job.ID)
		jobs.DeleteMedia(job.FilePath)
		slog.Info("download delivery=proxy_refused", "reason", "ALLOW_RENDER_FILE_PROXY=false")
		writeError(w, errs.PlatformUnavailable("This file is not available from the app server."))
		return
	}
	file, err := os.Open(job.FilePath)
	if err != nil {
		writeError(w, errs.Unauthorized())
		return
	}
	info, err := file.Stat()
	if err != nil || info.IsDir() {
		file.Close()
		writeError(w, errs.Unauthorized())
		return
	}
	name := providers.ASCIIFilename(firstNonEmpty(job.FileName, claims.Name, "video.mp4"))
	mime := job.MimeType
	if mime == "" {
		mime = claims.MIME
	}
	if mime == "" {
		mime = "video/mp4"
	}
	short := job.ID
	if len(short) > 8 {
		short = short[:8]
	}
	counter := &byteCounter{ResponseWriter: w}
	counter.Header().Set("Content-Type", mime)
	counter.Header().Set("Content-Disposition", `attachment; filename="`+name+`"`)
	http.ServeContent(counter, r, name, info.ModTime(), file)
	slog.Info("download delivery=proxy_file", "job", short, "bytes", counter.n, "size", info.Size(), "range", r.Header.Get("Range"))
	file.Close()
	// The phone probes with a tiny range, then downloads the file in several
	// pieces. Deleting on that first check made the real save look unauthorized.
	if r.Header.Get("Range") == "" {
		s.Jobs.Pop(job.ID)
		jobs.DeleteMedia(job.FilePath)
	}
}

func (s *Server) prepare(jobID, rawURL, formatID, publicBase string) {
	ctx, cancel := context.WithTimeout(context.Background(), prepareTimeout)
	defer cancel()
	work, err := s.Jobs.WorkDir(jobID)
	if err != nil {
		s.Jobs.MarkFailed(jobID, "platform_unavailable", errs.PlatformUnavailable("").Message)
		return
	}
	result, err := s.Registry.Prepare(ctx, rawURL, formatID, work, func(p providers.Progress) {
		s.Jobs.SetProgress(jobID, p.Value, p.Downloaded, p.Total, p.Speed, p.Phase)
	})
	if err != nil {
		_ = os.RemoveAll(work)
		s.failJob(jobID, err)
		return
	}
	if result.Filesize > s.Config.MaxDownloadBytes {
		jobs.DeleteMedia(result.Path)
		s.Jobs.MarkFailed(jobID, "file_too_large", errs.FileTooLarge(s.Config.MaxDownloadBytes).Message)
		return
	}
	s.publishPrepared(ctx, jobID, result, publicBase)
}

// publishPrepared stores a finished file on object storage and deletes the Render copy.
// With no object storage configured, the temp file is served once so the download can finish.
func (s *Server) publishPrepared(ctx context.Context, jobID string, result providers.DownloadResult, publicBase string) {
	size := result.Filesize
	stored, putErr := s.putObject(ctx, result)
	if putErr != nil && putErr.Error() != "object storage disabled" {
		// One more try for a brief network or storage hiccup.
		slog.Info("object storage upload failed, retrying", "err", safeStorageErr(putErr))
		select {
		case <-ctx.Done():
		case <-time.After(2 * time.Second):
			stored, putErr = s.putObject(ctx, result)
		}
	}
	if putErr == nil {
		s.Jobs.MarkReady(jobID, "", result.MIME, result.Name, stored, &size)
		jobs.DeleteMedia(result.Path)
		slog.Info("download delivery=object_storage", "host", urlHost(stored), "size", size, "render_bytes", 0)
		return
	}
	slog.Info("object storage upload failed", "err", safeStorageErr(putErr))
	if !s.preparedProxyAllowed() {
		jobs.DeleteMedia(result.Path)
		message := "The prepared file could not be stored. Try again later."
		if putErr != nil && putErr.Error() == "object storage disabled" {
			message = "Object storage is not configured."
		}
		s.Jobs.MarkFailed(jobID, "platform_unavailable", message)
		slog.Info("download delivery=prepare_local_failed", "code", "platform_unavailable", "message", "object storage required")
		return
	}
	token, err := s.Tokens.IssueJob(jobID, result.MIME, result.Name)
	if err != nil {
		jobs.DeleteMedia(result.Path)
		s.Jobs.MarkFailed(jobID, "platform_unavailable", errs.PlatformUnavailable("").Message)
		return
	}
	s.Jobs.MarkReady(jobID, result.Path, result.MIME, result.Name, strings.TrimRight(publicBase, "/")+"/api/v1/files/"+token, &size)
	slog.Info("download delivery=proxy_file", "size", size)
}

// preparedProxyAllowed serves the temp file when object storage is not
// configured, so a Chrome download can finish. A configured store that fails
// still fails the job unless ALLOW_RENDER_FILE_PROXY is true.
func (s *Server) preparedProxyAllowed() bool {
	if s.Config.AllowRenderFileProxy {
		return true
	}
	return s.Objects == nil || !s.Objects.Enabled()
}

func (s *Server) putObject(ctx context.Context, result providers.DownloadResult) (string, error) {
	if s.Objects == nil || !s.Objects.Enabled() {
		return "", errors.New("object storage disabled")
	}
	stored, err := s.Objects.Put(ctx, result.Path, result.Name, result.MIME)
	if err != nil {
		return "", err
	}
	if strings.TrimSpace(stored) == "" {
		return "", errors.New("object storage returned an empty url")
	}
	validator := s.Validator
	if validator == nil {
		validator = security.NewValidator()
	}
	if _, err := validator.Validate(ctx, stored); err != nil {
		return "", errors.New("stored url rejected")
	}
	return stored, nil
}

func urlHost(raw string) string {
	parsed, err := url.Parse(raw)
	if err != nil || parsed.Hostname() == "" {
		return "unknown"
	}
	return parsed.Hostname()
}

func safeStorageErr(err error) string {
	if err == nil {
		return ""
	}
	msg := err.Error()
	lower := strings.ToLower(msg)
	if strings.Contains(msg, "X-Amz-") || strings.Contains(lower, "secret") || strings.Contains(msg, "Signature=") || strings.Contains(lower, "aws4-hmac-sha256") {
		return "object storage error"
	}
	if len(msg) > 180 {
		msg = msg[:180]
	}
	return msg
}

func (s *Server) failJob(id string, err error) {
	var api *errs.Error
	if errors.As(err, &api) {
		s.Jobs.MarkFailed(id, api.Code, api.Message)
		slog.Info("download delivery=prepare_local_failed", "code", api.Code, "message", api.Message)
		return
	}
	fallback := errs.PlatformUnavailable("")
	s.Jobs.MarkFailed(id, fallback.Code, fallback.Message)
	slog.Info("download delivery=prepare_local_failed", "code", fallback.Code)
}

func (s *Server) requireKey(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if err := auth.Authorize(r, s.Config); err != nil {
			writeError(w, err)
			return
		}
		next.ServeHTTP(w, r)
	})
}

func (s *Server) securityHeaders(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		next.ServeHTTP(&secureWriter{ResponseWriter: w, path: r.URL.Path}, r)
	})
}

type secureWriter struct {
	http.ResponseWriter
	path  string
	wrote bool
}

func (w *secureWriter) WriteHeader(status int) {
	if w.wrote {
		return
	}
	w.wrote = true
	w.Header().Set("X-Content-Type-Options", "nosniff")
	w.Header().Set("X-Frame-Options", "DENY")
	w.Header().Set("Referrer-Policy", "no-referrer")
	if strings.HasPrefix(w.path, "/api/") || w.path == "/health" {
		w.Header().Set("Cache-Control", "no-store")
	}
	w.ResponseWriter.WriteHeader(status)
}

func (w *secureWriter) Write(p []byte) (int, error) {
	if !w.wrote {
		w.WriteHeader(http.StatusOK)
	}
	return w.ResponseWriter.Write(p)
}

func (w *secureWriter) Flush() {
	if flusher, ok := w.ResponseWriter.(http.Flusher); ok {
		flusher.Flush()
	}
}

func (s *Server) limit(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		limit, ok := s.limiter.limitFor(r.URL.Path)
		if !ok {
			next.ServeHTTP(w, r)
			return
		}
		if !s.limiter.allow(clientIP(r), r.URL.Path, limit) {
			writeError(w, errs.RateLimited())
			return
		}
		next.ServeHTTP(w, r)
	})
}

type rateLimiter struct {
	mu       sync.Mutex
	analyze  int
	download int
	hits     map[string][]time.Time
}

func (l *rateLimiter) limitFor(path string) (int, bool) {
	switch {
	case strings.HasSuffix(path, "/analyze"):
		return l.analyze, true
	case strings.HasSuffix(path, "/download"):
		return l.download, true
	default:
		return 0, false
	}
}

func (l *rateLimiter) allow(ip, path string, limit int) bool {
	parts := strings.Split(path, "/")
	bucket := path
	if len(parts) > 3 {
		bucket = parts[3]
	}
	key := ip + ":" + bucket
	now := time.Now()
	l.mu.Lock()
	defer l.mu.Unlock()
	window := l.hits[key]
	kept := window[:0]
	for _, hit := range window {
		if now.Sub(hit) <= time.Minute {
			kept = append(kept, hit)
		}
	}
	if len(kept) >= limit {
		l.hits[key] = kept
		return false
	}
	l.hits[key] = append(kept, now)
	return true
}

// clientIP is the caller's address for rate limits. On Render, traffic comes
// through Cloudflare, which always sets CF-Connecting-IP itself and
// overwrites any value a client sends, so it is trusted first.
// X-Forwarded-For is only a fallback: its first entry can be typed by the
// client when no proxy rewrites it.
func clientIP(r *http.Request) string {
	if value := strings.TrimSpace(r.Header.Get("CF-Connecting-IP")); value != "" && net.ParseIP(value) != nil {
		return value
	}
	if forwarded := r.Header.Get("X-Forwarded-For"); forwarded != "" {
		if ip := strings.TrimSpace(strings.Split(forwarded, ",")[0]); ip != "" {
			return ip
		}
	}
	host, _, err := net.SplitHostPort(r.RemoteAddr)
	if err != nil {
		if r.RemoteAddr == "" {
			return "unknown"
		}
		return r.RemoteAddr
	}
	return host
}

func publicBase(r *http.Request, cfg config.Config) string {
	host := firstHeader(r, "X-Forwarded-Host", "Host")
	host = strings.TrimSpace(strings.Split(host, ",")[0])
	proto := firstHeader(r, "X-Forwarded-Proto", "X-Forwarded-Protocol")
	proto = strings.TrimSpace(strings.Split(proto, ",")[0])
	if proto == "" {
		if isHTTPSProxyHost(host) {
			proto = "https"
		} else if r.TLS != nil {
			proto = "https"
		} else {
			proto = "http"
		}
	}
	local := host == "" || strings.HasPrefix(host, "127.0.0.1") || strings.HasPrefix(host, "localhost") || strings.HasPrefix(host, "10.0.2.2") || strings.HasPrefix(host, "0.0.0.0")
	if local {
		return strings.TrimRight(cfg.PublicBaseURL, "/")
	}
	return strings.TrimRight(proto+"://"+host, "/")
}

func firstHeader(r *http.Request, names ...string) string {
	for _, name := range names {
		if value := strings.TrimSpace(r.Header.Get(name)); value != "" {
			return value
		}
	}
	return ""
}

func readJSON(w http.ResponseWriter, r *http.Request, dest any) error {
	r.Body = http.MaxBytesReader(w, r.Body, 1<<20)
	defer r.Body.Close()
	dec := json.NewDecoder(r.Body)
	if err := dec.Decode(dest); err != nil {
		return errs.InvalidURL("That URL is not valid.")
	}
	return nil
}

func writeJSON(w http.ResponseWriter, status int, value any) {
	var buf bytes.Buffer
	enc := json.NewEncoder(&buf)
	enc.SetEscapeHTML(false)
	if err := enc.Encode(value); err != nil {
		http.Error(w, `{"success":false,"error":{"code":"platform_unavailable","message":"The source platform is temporarily unavailable. Try again later."}}`, http.StatusServiceUnavailable)
		return
	}
	w.Header().Set("Content-Type", "application/json; charset=utf-8")
	w.WriteHeader(status)
	_, _ = w.Write(buf.Bytes())
}

func writeError(w http.ResponseWriter, err error) {
	var api *errs.Error
	if !errors.As(err, &api) || api == nil {
		api = errs.PlatformUnavailable("")
	}
	writeJSON(w, api.StatusCode, models.ErrorResponse{
		Success: false,
		Error:   models.ErrorBody{Code: api.Code, Message: api.Message},
	})
}

func firstNonEmpty(values ...string) string {
	for _, value := range values {
		if strings.TrimSpace(value) != "" {
			return value
		}
	}
	return ""
}
