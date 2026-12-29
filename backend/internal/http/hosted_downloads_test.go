package server

import (
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/aviation256444-boop/socialsave/backend/internal/errs"
)

func TestHostedModeRejectsVideoDownloadEndpoints(t *testing.T) {
	app := testApp(t)
	app.Config.LocalEngine = false
	want := errs.HostedDownloadsDisabled("")

	cases := []struct {
		method string
		path   string
		body   string
	}{
		{http.MethodPost, "/api/v1/analyze", `{"url":"https://example.com/video.mp4"}`},
		{http.MethodPost, "/api/v1/download", `{"url":"https://example.com/video.mp4","format_id":"best"}`},
		{http.MethodGet, "/api/v1/download/job-1", ""},
		{http.MethodGet, "/api/v1/files/not-a-real-token", ""},
	}
	for _, item := range cases {
		response := httptest.NewRecorder()
		var request *http.Request
		if item.body == "" {
			request = httptest.NewRequest(item.method, item.path, nil)
		} else {
			request = httptest.NewRequest(item.method, item.path, strings.NewReader(item.body))
		}
		app.Router().ServeHTTP(response, request)
		if response.Code != http.StatusGone {
			t.Fatalf("%s %s status %d body %s", item.method, item.path, response.Code, response.Body.String())
		}
		var payload struct {
			Success bool `json:"success"`
			Error   struct {
				Code    string `json:"code"`
				Message string `json:"message"`
			} `json:"error"`
		}
		if err := json.Unmarshal(response.Body.Bytes(), &payload); err != nil {
			t.Fatalf("%s decode: %v", item.path, err)
		}
		if payload.Success || payload.Error.Code != want.Code || payload.Error.Message != want.Message {
			t.Fatalf("%s envelope %#v", item.path, payload)
		}
	}

	health := httptest.NewRecorder()
	app.Router().ServeHTTP(health, httptest.NewRequest(http.MethodGet, "/health", nil))
	if health.Code != http.StatusOK {
		t.Fatalf("health %d %s", health.Code, health.Body.String())
	}
	platforms := httptest.NewRecorder()
	app.Router().ServeHTTP(platforms, httptest.NewRequest(http.MethodGet, "/api/v1/platforms", nil))
	if platforms.Code != http.StatusOK {
		t.Fatalf("platforms %d %s", platforms.Code, platforms.Body.String())
	}

	playlist := httptest.NewRecorder()
	app.Router().ServeHTTP(playlist, httptest.NewRequest(http.MethodPost, "/api/v1/playlist", strings.NewReader(`{"url":"nope"}`)))
	if playlist.Code == http.StatusGone || strings.Contains(playlist.Body.String(), want.Message) {
		t.Fatalf("hosted playlist lookup must stay available, got %d %s", playlist.Code, playlist.Body.String())
	}
	if playlist.Code != http.StatusBadRequest {
		t.Fatalf("hosted playlist validation status %d body %s", playlist.Code, playlist.Body.String())
	}
}

func TestHostedRefusalMentionsSettingsOrApkByVersion(t *testing.T) {
	app := testApp(t)
	app.Config.LocalEngine = false

	unknown := httptest.NewRecorder()
	app.Router().ServeHTTP(unknown, httptest.NewRequest(http.MethodPost, "/api/v1/analyze", strings.NewReader(`{"url":"https://example.com/video.mp4"}`)))
	if unknown.Code != http.StatusGone || !strings.Contains(unknown.Body.String(), "Download on this phone") || !strings.Contains(unknown.Body.String(), errs.LatestAndroidApkURL) {
		t.Fatalf("unknown client message: %s", unknown.Body.String())
	}

	legacy := httptest.NewRecorder()
	legacyReq := httptest.NewRequest(http.MethodPost, "/api/v1/analyze", strings.NewReader(`{"url":"https://example.com/video.mp4"}`))
	legacyReq.Header.Set("X-SocialSave-Version", "1.0.36")
	app.Router().ServeHTTP(legacy, legacyReq)
	if !strings.Contains(legacy.Body.String(), errs.LatestAndroidApkURL) || strings.Contains(legacy.Body.String(), "Download on this phone") {
		t.Fatalf("legacy client message: %s", legacy.Body.String())
	}

	modern := httptest.NewRecorder()
	modernReq := httptest.NewRequest(http.MethodPost, "/api/v1/analyze", strings.NewReader(`{"url":"https://example.com/video.mp4"}`))
	modernReq.Header.Set("X-SocialSave-Version", "1.0.131")
	app.Router().ServeHTTP(modern, modernReq)
	if !strings.Contains(modern.Body.String(), "Download on this phone") || strings.Contains(modern.Body.String(), errs.LatestAndroidApkURL) {
		t.Fatalf("settings client message: %s", modern.Body.String())
	}
}

func TestLocalEngineStillAllowsAnalyzeValidation(t *testing.T) {
	app := testApp(t)
	app.Config.LocalEngine = true
	response := httptest.NewRecorder()
	request := httptest.NewRequest(http.MethodPost, "/api/v1/analyze", strings.NewReader(`{"url":"nope"}`))
	app.Router().ServeHTTP(response, request)
	if response.Code != http.StatusBadRequest {
		t.Fatalf("local engine analyze status %d body %s", response.Code, response.Body.String())
	}
	if strings.Contains(response.Body.String(), "Download on this phone") {
		t.Fatal("LOCAL_ENGINE=1 must keep the download API open")
	}
	playlist := httptest.NewRecorder()
	app.Router().ServeHTTP(playlist, httptest.NewRequest(http.MethodPost, "/api/v1/playlist", strings.NewReader(`{"url":"nope"}`)))
	if playlist.Code != http.StatusBadRequest {
		t.Fatalf("local engine playlist status %d body %s", playlist.Code, playlist.Body.String())
	}
}
