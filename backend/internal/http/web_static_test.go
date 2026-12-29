package server

import (
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"testing"
)

func TestWebStaticCacheControlAndRevalidate(t *testing.T) {
	dir := t.TempDir()
	files := map[string]string{
		"index.html":                    "<title>SocialSave</title>",
		"flutter_service_worker.js":     "self.addEventListener('install',()=>{});",
		"version.json":                  `{"version":"1.0.0"}`,
		"manifest.json":                 `{"name":"SocialSave"}`,
		"flutter_bootstrap.js":          "console.log('boot')",
		"flutter.js":                    "console.log('loader')",
		"main.dart.js":                  "console.log('app')",
		"assets/FontManifest.json":      "[]",
		"canvaskit/canvaskit.js":        "console.log('ck')",
		"icons/Icon-192.png":            "png",
		"favicon.png":                   "png",
		".last_build_id":                "abc123",
		"assets/AssetManifest.bin.json": `{}`,
	}
	for name, body := range files {
		path := filepath.Join(dir, filepath.FromSlash(name))
		if err := os.MkdirAll(filepath.Dir(path), 0o755); err != nil {
			t.Fatal(err)
		}
		if err := os.WriteFile(path, []byte(body), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	app := testApp(t)
	app.Config.WebRoot = dir

	short := []string{"/", "/index.html", "/flutter_service_worker.js", "/version.json", "/manifest.json", "/flutter_bootstrap.js", "/flutter.js", "/main.dart.js", "/assets/FontManifest.json", "/assets/AssetManifest.bin.json", "/canvaskit/canvaskit.js", "/.last_build_id", "/chat"}
	for _, path := range short {
		response := httptest.NewRecorder()
		app.Router().ServeHTTP(response, httptest.NewRequest(http.MethodGet, path, nil))
		if response.Code != http.StatusOK {
			t.Fatalf("%s status %d", path, response.Code)
		}
		if got := response.Header().Get("Cache-Control"); got != "no-cache" {
			t.Fatalf("%s Cache-Control %q", path, got)
		}
		if response.Header().Get("ETag") == "" {
			t.Fatalf("%s missing ETag", path)
		}
		if response.Header().Get("Last-Modified") == "" {
			t.Fatalf("%s missing Last-Modified", path)
		}
	}

	for _, path := range short {
		response := httptest.NewRecorder()
		app.Router().ServeHTTP(response, httptest.NewRequest(http.MethodGet, path, nil))
		etag := response.Header().Get("ETag")
		cached := httptest.NewRecorder()
		request := httptest.NewRequest(http.MethodGet, path, nil)
		request.Header.Set("If-None-Match", etag)
		app.Router().ServeHTTP(cached, request)
		if cached.Code != http.StatusNotModified {
			t.Fatalf("%s If-None-Match status %d", path, cached.Code)
		}
		if cached.Header().Get("Cache-Control") != "no-cache" {
			t.Fatalf("%s 304 lost Cache-Control", path)
		}
	}

	long := []string{"/icons/Icon-192.png", "/favicon.png"}
	for _, path := range long {
		response := httptest.NewRecorder()
		app.Router().ServeHTTP(response, httptest.NewRequest(http.MethodGet, path, nil))
		if response.Code != http.StatusOK {
			t.Fatalf("%s status %d", path, response.Code)
		}
		if got := response.Header().Get("Cache-Control"); got != "public, max-age=604800" {
			t.Fatalf("%s Cache-Control %q", path, got)
		}
		etag := response.Header().Get("ETag")
		if etag == "" || response.Header().Get("Last-Modified") == "" {
			t.Fatalf("%s missing validators", path)
		}
		cached := httptest.NewRecorder()
		request := httptest.NewRequest(http.MethodGet, path, nil)
		request.Header.Set("If-None-Match", etag)
		app.Router().ServeHTTP(cached, request)
		if cached.Code != http.StatusNotModified {
			t.Fatalf("%s If-None-Match status %d", path, cached.Code)
		}
		if cached.Header().Get("Cache-Control") != "public, max-age=604800" {
			t.Fatalf("%s 304 lost Cache-Control", path)
		}
		modified := httptest.NewRecorder()
		since := httptest.NewRequest(http.MethodGet, path, nil)
		since.Header.Set("If-Modified-Since", response.Header().Get("Last-Modified"))
		app.Router().ServeHTTP(modified, since)
		if modified.Code != http.StatusNotModified {
			t.Fatalf("%s If-Modified-Since status %d", path, modified.Code)
		}
	}

	health := httptest.NewRecorder()
	app.Router().ServeHTTP(health, httptest.NewRequest(http.MethodGet, "/health", nil))
	if health.Header().Get("Cache-Control") != "no-store" {
		t.Fatalf("health Cache-Control %q", health.Header().Get("Cache-Control"))
	}
}
