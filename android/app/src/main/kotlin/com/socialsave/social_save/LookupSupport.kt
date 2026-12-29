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
    private val tiktokId = Regex("""/(?:video|photo|v)/(\d{8,})""")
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
        val formats = formatsArray(json) ?: return true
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
}
