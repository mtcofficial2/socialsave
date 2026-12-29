package server

import (
	"fmt"
	"net/http"
	"os"
	"path"
	"strings"
)

const (
	webCacheRevalidate = "no-cache"
	webCacheLong       = "public, max-age=604800"
)

// webCacheControl picks a Cache-Control value for a Flutter web file.
// Release-tied files revalidate with ETag so a new deploy is picked up
// without sending unchanged bytes again. Icons and the favicon rarely
// change and can stay cached for a week.
func webCacheControl(rel string) string {
	rel = strings.TrimPrefix(path.Clean("/"+rel), "/")
	base := path.Base(rel)
	switch {
	case strings.HasPrefix(rel, "icons/"), base == "favicon.png":
		return webCacheLong
	default:
		return webCacheRevalidate
	}
}

func webETag(info os.FileInfo) string {
	return fmt.Sprintf(`"%x-%x"`, info.ModTime().Unix(), info.Size())
}

func etagMatches(header, etag string) bool {
	if header == "" || etag == "" {
		return false
	}
	for _, part := range strings.Split(header, ",") {
		part = strings.TrimSpace(part)
		part = strings.TrimPrefix(part, "W/")
		if part == etag || part == "*" {
			return true
		}
	}
	return false
}

func serveWebFile(w http.ResponseWriter, r *http.Request, target, rel string) {
	info, err := os.Stat(target)
	if err != nil || info.IsDir() {
		http.NotFound(w, r)
		return
	}
	etag := webETag(info)
	w.Header().Set("Cache-Control", webCacheControl(rel))
	w.Header().Set("ETag", etag)
	if etagMatches(r.Header.Get("If-None-Match"), etag) {
		w.WriteHeader(http.StatusNotModified)
		return
	}
	file, err := os.Open(target)
	if err != nil {
		http.NotFound(w, r)
		return
	}
	defer file.Close()
	// ServeContent keeps /index.html as a real file. ServeFile would redirect
	// that path to /, which would drop the cache headers we just set.
	http.ServeContent(w, r, info.Name(), info.ModTime(), file)
}
