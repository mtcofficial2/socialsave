package com.socialsave.social_save

import java.net.ConnectException
import java.net.InetSocketAddress
import java.net.NoRouteToHostException
import java.net.Socket
import java.net.SocketException
import java.net.SocketTimeoutException
import java.net.URI
import java.net.UnknownHostException

/**
 * Pure helpers for on-phone link lookup: cache keys, stream expiry, and a
 * short TCP reachability probe. Kept free of Android APIs so the rules can
 * be unit-tested on a plain JVM.
 */
object LookupSupport {
    const val PROBE_TIMEOUT_MS = 8_000
    const val STREAM_MIN_REMAINING_SEC = 180L

    private val ytId = Regex("""(?:youtu\.be/|[?&]v=|/(?:shorts|embed|live|v)/)([A-Za-z0-9_-]{11})""")
    // Android org.json.JSONObject.toString() writes '/' as '\/', so a saved
    // lookup can contain \/video\/<id> instead of /video/<id>.
    private val tiktokId = Regex("""\\?/(?:video|photo|v)\\?/(\d{8,})""")
    private val instagramId = Regex(
        """(?:instagram\.com|instagr\.am)/(?:p|reel|reels|tv)/([A-Za-z0-9_-]+)""",
        RegexOption.IGNORE_CASE,
    )
    private val facebookId = Regex(
        """(?:facebook\.com|fb\.com)/(?:reel|reels|videos)/(\d{8,})|[?&]v=(\d{8,})""",
        RegexOption.IGNORE_CASE,
    )
    private val xStatusId = Regex(
        """(?:x|twitter)\.com/(?:[^/]+/)?status(?:es)?/(\d+)""",
        RegexOption.IGNORE_CASE,
    )
    private val trackingParam = Regex(
        """^(si|feature|pp|utm_[a-z]+|igsh|igshid|is_from_webapp|sender_device|_r|_t|fbclid|s|t|ref|ref_src|ref_url)=""",
        RegexOption.IGNORE_CASE,
    )
    private val expireQuery = Regex("""[?&]expire=(\d{9,})""")
    private val oeQuery = Regex("""[?&]oe=([0-9A-Fa-f]{8,})""")

    enum class Probe { OK, UNREACHABLE, TIMEOUT, SKIP }

    fun isYouTube(url: String): Boolean {
        val u = url.lowercase()
        return u.contains("youtube.com/") || u.contains("youtu.be/") || u.contains("youtube-nocookie.com/")
    }

    /** One key per video when the id is in the URL; otherwise a normalized URL. */
    fun cacheKey(url: String): String {
        val u = url.trim()
        if (isYouTube(u)) ytId.find(u)?.let { return "yt:" + it.groupValues[1] }
        tiktokId.find(u)?.let { return "tt:" + it.groupValues[1] }
        instagramId.find(u)?.let { return "ig:" + it.groupValues[1] }
        val lower = u.lowercase()
        if (lower.contains("facebook.") || lower.contains("fb.com") || lower.contains("fb.watch")) {
            facebookId.find(u)?.let { match ->
                val id = match.groupValues.drop(1).firstOrNull { it.isNotEmpty() }
                if (!id.isNullOrEmpty()) return "fb:$id"
            }
        }
        if (lower.contains("x.com/") || lower.contains("twitter.com/")) {
            xStatusId.find(u)?.let { return "x:" + it.groupValues[1] }
        }
        return normalizeUrl(u)
    }

    /**
     * Android's JSONObject.toString() escapes every '/'. JSON readers accept
     * '\/', but text searches for "/video/<id>" do not. Undo that escape
     * without turning a literal backslash-plus-slash ('\\/') into '/'.
     */
    fun unescapeJsonSolidus(json: String): String {
        if (!json.contains("\\/")) return json
        val out = StringBuilder(json.length)
        var i = 0
        while (i < json.length) {
            val c = json[i]
            if (c == '\\' && i + 1 < json.length) {
                val next = json[i + 1]
                if (next == '/') out.append('/')
                else {
                    out.append(c)
                    out.append(next)
                }
                i += 2
            } else {
                out.append(c)
                i++
            }
        }
        return out.toString()
    }

    fun tiktokVideoId(text: String): String? =
        tiktokId.find(text)?.groupValues?.get(1)

    fun jsonStringField(json: String, field: String): String? {
        val plain = unescapeJsonSolidus(json)
        val fieldRe = Regex(""""${Regex.escape(field)}"\s*:\s*"((?:\\.|[^"\\])*)"""")
        val raw = fieldRe.find(plain)?.groupValues?.get(1) ?: return null
        return unescapeJsonString(raw)
    }

    private fun unescapeJsonString(raw: String): String {
        if (!raw.contains('\\')) return raw
        val out = StringBuilder(raw.length)
        var i = 0
        while (i < raw.length) {
            val c = raw[i]
            if (c == '\\' && i + 1 < raw.length) {
                when (val next = raw[i + 1]) {
                    '/', '\\', '"' -> out.append(next)
                    'n' -> out.append('\n')
                    't' -> out.append('\t')
                    'r' -> out.append('\r')
                    else -> {
                        out.append(c)
                        out.append(next)
                    }
                }
                i += 2
            } else {
                out.append(c)
                i++
            }
        }
        return out.toString()
    }

    /**
     * Every cache key a lookup should be stored under. The paste can be a
     * short vm/vt.tiktok.com (or other share) link, while the save is asked
     * with the canonical webpage URL from the lookup JSON.
     */
    fun cacheKeys(url: String, json: String = ""): List<String> {
        val keys = LinkedHashSet<String>()
        fun addFrom(text: String?) {
            if (text.isNullOrBlank()) return
            keys += cacheKey(text)
            tiktokVideoId(text)?.let { keys += "tt:$it" }
        }
        addFrom(url)
        if (json.isNotBlank()) {
            addFrom(jsonStringField(json, "webpage_url"))
            addFrom(jsonStringField(json, "original_url"))
            tiktokVideoId(json)?.let { keys += "tt:$it" }
            val extractor = jsonStringField(json, "extractor")
                ?: jsonStringField(json, "ie_key")
                ?: ""
            if (extractor.contains("TikTok", ignoreCase = true)) {
                jsonStringField(json, "id")
                    ?.takeIf { id -> id.matches(Regex("""\d{8,}""")) }
                    ?.let { keys += "tt:$it" }
            }
        }
        return keys.toList()
    }

    fun isTikTok(url: String): Boolean {
        val host = try {
            URI(url.trim()).host?.lowercase().orEmpty()
        } catch (_: Exception) {
            url.lowercase()
        }
        return host.contains("tiktok")
    }

    fun looksLikeHttp403(message: String?): Boolean {
        val m = (message ?: "").lowercase()
        return m.contains("http error 403") ||
            m.contains("403: forbidden") ||
            (m.contains("403") && m.contains("forbidden"))
    }

    fun tiktokForbiddenMessage(): String =
        "TikTok refused this download. Wait a moment, then tap Retry."

    fun normalizeUrl(url: String): String {
        val trimmed = url.trim()
        val uri = try {
            URI(trimmed)
        } catch (_: Exception) {
            return trimmed.removeSuffix("/")
        }
        val scheme = (uri.scheme ?: "https").lowercase().let { if (it == "http") "https" else it }
        var host = (uri.host ?: "").lowercase()
        if (host.startsWith("www.")) host = host.removePrefix("www.")
        if (host.startsWith("m.") && (host.contains("youtube.") || host.contains("facebook.") || host.contains("instagram."))) {
            host = host.removePrefix("m.")
        }
        if (host == "twitter.com" || host == "mobile.twitter.com" || host == "mobile.x.com") host = "x.com"
        val path = (uri.path ?: "").removeSuffix("/").ifEmpty { "" }
        val kept = (uri.rawQuery ?: "")
            .split('&')
            .filter { it.isNotEmpty() && !trackingParam.containsMatchIn(it) }
        val base = buildString {
            append(scheme).append("://").append(host.ifEmpty { trimmed })
            if (host.isNotEmpty()) append(path)
        }
        return if (kept.isEmpty()) base else base + "?" + kept.joinToString("&")
    }

    /**
     * False when a media format URL expires within [STREAM_MIN_REMAINING_SEC].
     * Caption and thumbnail URLs are ignored. JSON with no format expiry is kept;
     * the TTL still applies.
     */
    fun streamsFresh(json: String, nowSec: Long, minRemainingSec: Long = STREAM_MIN_REMAINING_SEC): Boolean {
        val plain = unescapeJsonSolidus(json)
        val formats = formatsArray(plain) ?: return true
        var soonest = Long.MAX_VALUE
        val url = Regex(""""url"\s*:\s*"(https:[^"]+)"""")
        for (match in url.findAll(formats)) {
            val media = match.groupValues[1]
            expireQuery.find(media)?.groupValues?.get(1)?.toLongOrNull()?.let { soonest = minOf(soonest, it) }
            oeQuery.find(media)?.groupValues?.get(1)?.toLongOrNull(16)?.let { soonest = minOf(soonest, it) }
        }
        if (soonest == Long.MAX_VALUE) return true
        return soonest - nowSec > minRemainingSec
    }

    /** The `"formats": [ ... ]` slice, or null when the key is absent. */
    fun formatsArray(json: String): String? {
        val key = json.indexOf("\"formats\"")
        if (key < 0) return null
        val start = json.indexOf('[', key)
        if (start < 0) return null
        var depth = 0
        for (i in start until json.length) {
            when (json[i]) {
                '[' -> depth++
                ']' -> {
                    depth--
                    if (depth == 0) return json.substring(start, i + 1)
                }
            }
        }
        return null
    }

    fun siteName(url: String): String {
        val host = try {
            URI(url.trim()).host?.lowercase().orEmpty()
        } catch (_: Exception) {
            url.lowercase()
        }
        return when {
            host.contains("youtube") || host.contains("youtu.be") -> "YouTube"
            host.contains("facebook") || host.contains("fb.watch") || host == "fb.com" || host.endsWith(".fb.com") -> "Facebook"
            host.contains("instagram") || host.contains("instagr.am") -> "Instagram"
            host.contains("tiktok") -> "TikTok"
            host.contains("twitter") || host == "x.com" || host.endsWith(".x.com") -> "X"
            host.isNotEmpty() -> host.removePrefix("www.")
            else -> "This site"
        }
    }

    fun unreachableMessage(url: String): String {
        val site = siteName(url)
        return "$site can't be reached from this network. Check the connection or try another network, then tap Retry."
    }

    fun looksLikeUnreachable(message: String?): Boolean {
        val m = (message ?: "").lowercase()
        return m.contains("errno 7]") || m.contains("errno 101]") || m.contains("errno 111]") ||
            m.contains("errno 110]") || m.contains("no address associated") ||
            m.contains("network is unreachable") || m.contains("failed to resolve") ||
            m.contains("connection refused") || m.contains("name or service not known") ||
            m.contains("unknown host") || m.contains("nodename nor servname") ||
            m.contains("connect timeout") || m.contains("connection timed out") ||
            m.contains("can't be reached from this network") ||
            (m.contains("timed out") && (m.contains("connect") || m.contains("unable to download webpage")))
    }

    /**
     * TCP connect to the URL's host. Redirects are left to yt-dlp: this only
     * asks whether the first hop accepts a connection. Unexpected errors
     * return [Probe.SKIP] so a slow or unusual network is not treated as down.
     */
    fun probe(url: String, timeoutMs: Int = PROBE_TIMEOUT_MS): Probe {
        val uri = try {
            URI(url.trim())
        } catch (_: Exception) {
            return Probe.SKIP
        }
        val host = uri.host ?: return Probe.SKIP
        val port = when {
            uri.port > 0 -> uri.port
            uri.scheme.equals("http", ignoreCase = true) -> 80
            else -> 443
        }
        return try {
            Socket().use { socket ->
                socket.connect(InetSocketAddress(host, port), timeoutMs)
            }
            Probe.OK
        } catch (_: UnknownHostException) {
            Probe.UNREACHABLE
        } catch (_: SocketTimeoutException) {
            Probe.TIMEOUT
        } catch (_: ConnectException) {
            Probe.UNREACHABLE
        } catch (_: NoRouteToHostException) {
            Probe.UNREACHABLE
        } catch (e: SocketException) {
            val m = (e.message ?: "").lowercase()
            if (m.contains("unreachable") || m.contains("refused") || m.contains("reset") ||
                m.contains("timed out")
            ) {
                if (m.contains("timed out")) Probe.TIMEOUT else Probe.UNREACHABLE
            } else {
                Probe.SKIP
            }
        } catch (_: Exception) {
            Probe.SKIP
        }
    }

    fun probeFailed(result: Probe): Boolean = result == Probe.UNREACHABLE || result == Probe.TIMEOUT

    private const val H264 = "[vcodec~='^(avc|h264)']"
    private const val AAC = "[acodec~='^(mp4a|aac)']"
    // TikTok's "download" format is the watermarked share copy.
    private const val NOWM = "[format_id!=download]"

    /**
     * "auto" is the default and the TikTok-ready pick: up to 1080p, H.264 + AAC,
     * up to 30 fps first, so the prep step only has to repack. YouTube's only
     * progressive H.264 is 360p, so YouTube goes DASH-first; TikTok and the
     * rest offer progressive H.264 with sound, so those go progressive-first
     * (no merge). "original" and explicit heights keep higher quality.
     *
     * Portrait clips are taller than they are wide: a 1080x1920 Short is 1080p,
     * so a height pick also accepts a matching width.
     */
    fun selector(formatId: String, url: String): String {
        if (formatId == "audio") return "ba[ext=m4a]/ba/b"
        if (formatId == "audio-mp3") return "ba/b"
        if (formatId == "original") return "bv*+ba/b"
        val height = formatId.removeSuffix("p").toIntOrNull()
        if (formatId == "auto" || (height == null && formatId != "tiktok")) {
            // Best quality, no cap. The -S sort still takes H.264 at equal height.
            return "bv*+ba/b"
        }
        if (height == null || formatId == "tiktok") {
            // Long side <= 1920 means up to 1080p in portrait and landscape.
            val c = "[height<=?1920][width<=?1920]"
            return if (isYouTube(url)) {
                "bv*$c$H264[fps<=?30]+ba$AAC/bv*$c$H264+ba$AAC/bv*$c$H264+ba/bv*$c+ba/b$c/b"
            } else {
                "b$c$H264$NOWM[acodec!=none][fps<=?30]/b$c$H264$NOWM[acodec!=none]/bv*$c$H264$NOWM+ba/b$c$NOWM[acodec!=none]/bv*$c+ba/b"
            }
        }
        // Each slash is a yt-dlp alternative. A combined "[height<=N]/[width<=N]"
        // is not a format: the second half is a bare filter.
        val dash = "bv*[height<=$height]+ba/bv*[width<=$height]+ba/" +
            "b[height<=$height][acodec!=none][vcodec!=none]/" +
            "b[width<=$height][acodec!=none][vcodec!=none]/" +
            "b[height<=$height]/b[width<=$height]/b"
        // H.264 + AAC at the asked height. VP9, AV1, or Opus in an MP4 is
        // still 1080p or 720p, and TikTok says it could not decode it.
        // YouTube has no H.264 above 1080p. 70% of the height still counts
        // (a letterboxed 1920x804 frame is a 1080p film).
        val lo = height * 7 / 10
        return if (height <= 1080) {
            "bv*[height<=$height][height>=$lo]$H264+ba$AAC/" +
                "bv*[width<=$height][width>=$lo][height>$height]$H264+ba$AAC/" +
                "bv*[height<=$height][height>=$lo]$H264+ba[ext=m4a]/" +
                "bv*[width<=$height][width>=$lo][height>$height]$H264+ba[ext=m4a]/" +
                "b[height<=$height][height>=$lo]$H264[acodec!=none]/" +
                "b[width<=$height][width>=$lo][height>$height]$H264[acodec!=none]/" +
                "bv*[height<=$height]$H264+ba$AAC/" +
                "bv*[width<=$height][height>$height]$H264+ba$AAC/$dash"
        } else dash
    }
}
