// Package errs is the JSON error contract shared with the Flutter client.
package errs

import (
	"net/http"
	"strings"
)

// Error is a coded API failure. StatusCode is the HTTP status.
type Error struct {
	Code       string
	Message    string
	StatusCode int
}

func (e *Error) Error() string {
	if e == nil {
		return ""
	}
	return e.Code + ": " + e.Message
}

func newError(code, message string, status int) *Error {
	return &Error{Code: code, Message: message, StatusCode: status}
}

func InvalidURL(message string) *Error {
	if message == "" {
		message = "That URL cannot be used."
	}
	return newError("invalid_url", message, http.StatusBadRequest)
}

func UnsupportedPlatform() *Error {
	return newError(
		"unsupported_platform",
		"This platform is not supported, or it has been disabled.",
		http.StatusBadRequest,
	)
}

func PlatformDisabled() *Error {
	return newError(
		"platform_disabled",
		"This platform is turned off in the current configuration.",
		http.StatusForbidden,
	)
}

func PrivateVideo(message string) *Error {
	if message == "" {
		message = "Unable to access this video. Make sure the link is public and that downloading is permitted for this content."
	}
	return newError("private_video", message, http.StatusForbidden)
}

func RemovedVideo() *Error {
	return newError("removed_video", "This video is no longer available.", http.StatusNotFound)
}

func DownloadNotPermitted() *Error {
	return newError(
		"download_not_permitted",
		"This platform does not allow third-party apps to download the file. SocialSave will not bypass that restriction.",
		http.StatusForbidden,
	)
}

func UnsupportedFormat() *Error {
	return newError(
		"unsupported_format",
		"This file type is not a supported video format.",
		http.StatusUnsupportedMediaType,
	)
}

func FileTooLarge(maxBytes int64) *Error {
	if maxBytes <= 0 {
		maxBytes = 2 * 1024 * 1024 * 1024
	}
	megabytes := maxBytes / (1024 * 1024)
	if megabytes < 1 {
		megabytes = 1
	}
	limit := itoa(megabytes) + " MB"
	if megabytes >= 1024 && megabytes%1024 == 0 {
		limit = itoa(megabytes/1024) + " GB"
	}
	return newError(
		"file_too_large",
		"This file is larger than the "+limit+" download limit.",
		http.StatusRequestEntityTooLarge,
	)
}

func Unauthorized() *Error {
	return newError("unauthorized", "Missing or invalid API key.", http.StatusUnauthorized)
}

func PlatformUnavailable(message string) *Error {
	if message == "" {
		message = "The source platform is temporarily unavailable. Try again later."
	}
	return newError("platform_unavailable", message, http.StatusServiceUnavailable)
}

// LatestAndroidApkURL is the stable GitHub download for the newest published APK.
const LatestAndroidApkURL = "https://github.com/mtcofficial2/socialsave/releases/latest/download/SocialSave.apk"

// HostedDownloadsDisabled is returned by the Render API. Video analyze and
// download now run on the phone or the Windows engine, never on the hosted
// server. HTTP 410 is used so older apps show this message instead of
// treating 503 as a cold start and retrying.
//
// Released clients do not send an app version, so the default text names both
// the Settings switch (present since 1.0.37) and the latest APK. A client that
// sends X-SocialSave-Version gets a shorter message for that version.
func HostedDownloadsDisabled(version string) *Error {
	return newError("platform_unavailable", hostedDownloadMessage(version), http.StatusGone)
}

func hostedDownloadMessage(version string) string {
	switch clientDownloadKind(version) {
	case "legacy":
		return "This Social Save version cannot download videos on the phone. Install the latest APK: " + LatestAndroidApkURL
	case "settings":
		return "On-device downloads are turned off. Open Settings and turn on Download on this phone (no server)."
	default:
		return "Video downloads now run on your device. Open Settings and turn on Download on this phone (no server). If this version has no such setting, install the latest APK: " + LatestAndroidApkURL
	}
}

func clientDownloadKind(version string) string {
	major, minor, patch, ok := parseSemver(version)
	if !ok {
		return "unknown"
	}
	if major > 1 || (major == 1 && minor > 0) || (major == 1 && minor == 0 && patch >= 37) {
		return "settings"
	}
	return "legacy"
}

func parseSemver(raw string) (int, int, int, bool) {
	raw = strings.TrimSpace(raw)
	raw = strings.TrimPrefix(raw, "v")
	raw = strings.TrimPrefix(raw, "V")
	if raw == "" {
		return 0, 0, 0, false
	}
	parts := strings.Split(raw, ".")
	if len(parts) < 2 {
		return 0, 0, 0, false
	}
	nums := [3]int{}
	for i := 0; i < 3 && i < len(parts); i++ {
		n := 0
		for _, c := range parts[i] {
			if c < '0' || c > '9' {
				break
			}
			n = n*10 + int(c-'0')
		}
		nums[i] = n
	}
	return nums[0], nums[1], nums[2], true
}

func RateLimited() *Error {
	return newError(
		"rate_limited",
		"Too many requests. Please wait a moment and try again.",
		http.StatusTooManyRequests,
	)
}

func itoa(n int64) string {
	if n == 0 {
		return "0"
	}
	var buf [20]byte
	i := len(buf)
	for n > 0 {
		i--
		buf[i] = byte('0' + n%10)
		n /= 10
	}
	return string(buf[i:])
}
