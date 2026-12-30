package com.socialsave.social_save

import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.Log
import com.yausername.ffmpeg.FFmpeg
import com.yausername.youtubedl_android.YoutubeDL
import com.yausername.youtubedl_android.YoutubeDLRequest
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject
import java.io.File
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/**
 * "Download on this phone (no server)": yt-dlp + Python + ffmpeg + QuickJS
 * run on the phone through youtubedl-android (the engine Seal uses).
 * Only bundled for arm64-v8a; [supported] is false elsewhere.
 * Format ids match the server's ("original", "<h>p", "auto", "audio",
 * "audio-mp3") so the existing quality picker keeps working.
 */
object PhoneEngine {
    private const val CHANNEL = "socialsave/phone_engine"
    private val main = Handler(Looper.getMainLooper())
    private val pool = Executors.newCachedThreadPool()
    private val jobs = ConcurrentHashMap<String, Job>()
    @Volatile private var ready = false
    private const val TAG = "PhoneEngine"
    /** Info JSON from the last analyze per link, so the save skips a second extraction. */
    private val infoCache = ConcurrentHashMap<String, Pair<Long, File>>()
    private const val INFO_TTL_MS = 20 * 60 * 1000L
    private lateinit var app: Context

    private class Job(val id: String, val dir: File) {
        @Volatile var state = "processing"
        @Volatile var eta = -1L
        val tracker = EngineProgress()
        @Volatile var path: String? = null
        @Volatile var error: String? = null
    }

    fun register(context: Context, messenger: BinaryMessenger) {
        app = context.applicationContext
        MethodChannel(messenger, CHANNEL).setMethodCallHandler { call, result ->
            when (call.method) {
                "status" -> result.success(status())
                "prepare" -> background(result) { prepare(); status() }
                // App start / switch on: unpack Python + ffmpeg and start the
                // interpreter once, so the first paste does not pay for it.
                "warm" -> { pool.execute { try { prepare(); warmPython() } catch (_: Throwable) {} }; result.success(true) }
                "update" -> background(result) {
                    prepare()
                    val outcome = try {
                        YoutubeDL.updateYoutubeDL(app, YoutubeDL.UpdateChannel.STABLE)
                    } catch (e: Exception) {
                        YoutubeDL.updateYoutubeDL(app, YoutubeDL.UpdateChannel.NIGHTLY)
                    }
                    clearInfoCache()
                    mapOf("status" to (outcome?.name ?: "UNKNOWN"), "version" to YoutubeDL.version(app))
                }
                "ytSignedIn" -> result.success(YouTubeLogin.signedIn(app))
                "ytSignIn" -> { YouTubeLogin.start(app); result.success(true) }
                "ytSignOut" -> {
                    YouTubeLogin.signOut(app)
                    noteYouTubeAuth("out")
                    result.success(true)
                }
                "info" -> {
                    val url = call.argument<String>("url") ?: ""
                    val refresh = call.argument<Boolean>("refresh") ?: false
                    background(result) { info(url, refresh) }
                }
                "playlist" -> {
                    val url = call.argument<String>("url") ?: ""
                    background(result) { playlist(url) }
                }
                "start" -> {
                    val id = call.argument<String>("id") ?: ""
                    val url = call.argument<String>("url") ?: ""
                    // "<id>+tt" is a yes to TikTok-ready. Auto, Best, and Original
                    // then use the 1080p/30fps H.264 pick. An explicit height stays.
                    // The same ids without +tt stay uncapped.
                    val raw = call.argument<String>("formatId") ?: "auto"
                    val formatId = if (raw.endsWith("+tt")) {
                        when (val base = raw.removeSuffix("+tt")) {
                            "", "auto", "best", "original", "default" -> "tiktok"
                            else -> base
                        }
                    } else raw
                    try { start(id, url, formatId); result.success(true) }
                    catch (e: Exception) { result.error("engine", e.message ?: "Could not start", null) }
                }
                "job" -> {
                    val job = jobs[call.argument<String>("id") ?: ""]
                    result.success(job?.let {
                        it.tracker.snapshot() + mapOf("state" to it.state, "eta" to it.eta,
                            "path" to it.path, "error" to it.error)
                    })
                }
                "cancel" -> {
                    val id = call.argument<String>("id") ?: ""
                    jobs[id]?.let { it.state = "cancelled" }
                    try { YoutubeDL.destroyProcessById(id) } catch (_: Exception) {}
                    result.success(true)
                }
                "cleanup" -> {
                    val id = call.argument<String>("id") ?: ""
                    jobs.remove(id)?.dir?.deleteRecursively()
                    result.success(true)
                }
                "captions" -> {
                    val url = call.argument<String>("url") ?: ""
                    val beside = call.argument<String>("beside") ?: ""
                    background(result) { writeCaptions(url, beside) }
                }
                else -> result.notImplemented()
            }
        }
        // Old partial work from a killed process.
        pool.execute { File(app.cacheDir, "phone_engine").listFiles()?.forEach { it.deleteRecursively() } }
    }

    private fun supported(): Boolean =
        Build.SUPPORTED_ABIS.contains("arm64-v8a") &&
            File(app.applicationInfo.nativeLibraryDir, "libpython.zip.so").exists() &&
            File(app.applicationInfo.nativeLibraryDir, "libffmpeg.zip.so").exists()

    private fun status(): Map<String, Any?> = mapOf(
        "supported" to supported(),
        "ready" to ready,
        "version" to if (ready) YoutubeDL.version(app) else null,
    )

    @Synchronized
    private fun prepare() {
        if (ready) return
        if (!supported()) throw IllegalStateException("This phone can't run the on-phone engine (needs a 64-bit ARM phone).")
        YoutubeDL.init(app)
        FFmpeg.init(app)
        ready = true
    }

    @Volatile private var warmed = false
    /** First yt-dlp run loads Python modules from flash; do it before the user pastes. */
    private fun warmPython() {
        if (warmed) return
        try { YoutubeDL.execute(YoutubeDLRequest(emptyList()).addOption("--version")) } catch (_: Throwable) {}
        warmed = true
    }

    /** One key per video: shorts, youtu.be, watch and embed links (with or without si=) match. */
    private fun cacheKey(url: String): String = LookupSupport.cacheKey(url)

    private const val AUTH_STAMP = "yt_auth_stamp_v2"

    /**
     * Sign-in identity written by the app, not the cookie file's mtime.
     * yt-dlp rewrites that file on every exit, which used to wipe the cache.
     */
    fun noteYouTubeAuth(stamp: String) {
        if (!::app.isInitialized) return
        val previous = prefs().getString(AUTH_STAMP, null)
        prefs().edit().putString(AUTH_STAMP, stamp).remove("yt_cookie_stamp").apply()
        if (previous != null && previous != stamp) {
            clearInfoCache()
            Log.i(TAG, "lookup cache cleared: YouTube sign-in changed")
        }
    }

    /** Adopt the v2 stamp after an upgrade. A cookie rewrite is not a new login. */
    private fun syncCookieCache() {
        val previous = prefs().getString(AUTH_STAMP, null)
        if (previous != null) return
        val stamp = if (YouTubeLogin.signedIn(app)) YouTubeLogin.accountStamp(app) else "out"
        prefs().edit().putString(AUTH_STAMP, stamp).remove("yt_cookie_stamp").apply()
    }

    private fun clearInfoCache() {
        infoCache.clear()
        File(app.cacheDir, "phone_engine_info").listFiles()?.forEach { it.delete() }
    }

    private fun cachedInfo(url: String, requireFreshStreams: Boolean = false): File? {
        syncCookieCache()
        var file: File? = null
        for (key in LookupSupport.cacheKeys(url)) {
            val hit = infoCache[key]
            file = when {
                hit != null -> {
                    if (SystemClock.elapsedRealtime() - hit.first > INFO_TTL_MS || !hit.second.isFile) {
                        infoCache.remove(key)
                        null
                    } else hit.second
                }
                else -> {
                    // The file outlives the in-memory map, so a save still skips a second
                    // TikTok page fetch after the process has been backgrounded.
                    val disk = infoFile(key)
                    if (!disk.isFile || System.currentTimeMillis() - disk.lastModified() > INFO_TTL_MS) null
                    else {
                        infoCache[key] = SystemClock.elapsedRealtime() to disk
                        disk
                    }
                }
            }
            if (file != null) break
        }
        val found = file ?: return null
        if (requireFreshStreams) {
            val json = try { found.readText() } catch (_: Throwable) { return null }
            if (!LookupSupport.streamsFresh(json, System.currentTimeMillis() / 1000)) {
                Log.i(TAG, "lookup cache miss: stream urls expired")
                forget(url)
                return null
            }
        }
        return found
    }

    private fun cacheMissReason(url: String): String {
        val key = cacheKey(url)
        val hit = infoCache[key]
        val disk = infoFile(key)
        return when {
            hit == null && !disk.isFile -> "no saved lookup"
            hit != null && SystemClock.elapsedRealtime() - hit.first > INFO_TTL_MS -> "saved lookup expired"
            disk.isFile && System.currentTimeMillis() - disk.lastModified() > INFO_TTL_MS -> "saved lookup expired"
            else -> "saved lookup unusable"
        }
    }

    private fun forget(url: String) {
        val key = cacheKey(url)
        val file = infoCache[key]?.second ?: infoFile(key).takeIf { it.isFile }
        val json = try { file?.readText() } catch (_: Throwable) { null }
        for (alias in LookupSupport.cacheKeys(url, json ?: "")) {
            infoCache.remove(alias)
            infoFile(alias).delete()
            captionFile(alias).delete()
        }
    }

    private fun cachedJson(url: String): String? {
        val file = cachedInfo(url, requireFreshStreams = true) ?: return null
        val json = try { file.readText() } catch (_: Throwable) { return null }
        return json.takeIf { it.contains('{') && hasVideo(it) }
    }

    private fun <T> background(result: MethodChannel.Result, work: () -> T) {
        pool.execute {
            try {
                val value = work()
                main.post { result.success(value) }
            } catch (e: Throwable) {
                val message = cleanError(e.message ?: e.javaClass.simpleName)
                main.post { result.error("engine", message, null) }
            }
        }
    }

    private fun info(url: String, refresh: Boolean = false): String {
        if (refresh) forget(url)
        else cachedJson(url)?.let {
            Log.i(TAG, "lookup reused saved result")
            return it
        }
        prepare()
        return withClients(url) { clients ->
            val request = YoutubeDLRequest(url)
                .addOption("--dump-single-json")
                .addOption("--no-playlist")
                .addOption("--ignore-config")
                .addOption("--no-warnings")
                .addOption("--socket-timeout", if (clients != null) 8 else 25)
            youtubeOptions(request, clients)
            val raw = executeExtract(url, request)
            if (clients != null && !hasVideo(raw)) throw IllegalStateException("requested format is not available ($clients: no video formats)")
            val out = slimInfo(raw)
            remember(url, out, raw)
            out
        }
    }

    /** One retry when TikTok answers the first page fetch with 403. */
    private fun executeExtract(url: String, request: YoutubeDLRequest): String {
        return try {
            executeExtractOnce(url, request)
        } catch (e: YoutubeDL.CanceledException) {
            throw e
        } catch (e: Throwable) {
            if (!LookupSupport.isTikTok(url) || !LookupSupport.looksLikeHttp403(e.message)) throw e
            Log.w(TAG, "TikTok 403 on lookup, retrying once")
            try { Thread.sleep(1_200) } catch (_: InterruptedException) {}
            executeExtractOnce(url, request)
        }
    }

    private fun playlist(url: String): String {
        prepare()
        val request = YoutubeDLRequest(url)
            .addOption("--flat-playlist")
            .addOption("--dump-single-json")
            .addOption("--skip-download")
            .addOption("--ignore-config")
            .addOption("--no-warnings")
            .addOption("--playlist-end", "40")
            .addOption("--socket-timeout", "20")
        youtubeOptions(request, null)
        return executeExtract(url, request)
    }

    /**
     * Run yt-dlp while a TCP probe checks the first hop. The probe starts with
     * the extract, so a reachable site pays no extra wait. A refused, unroutable,
     * or black-holed host fails in about [LookupSupport.PROBE_TIMEOUT_MS]
     * instead of the 25 s socket timeout. HTTP redirects stay inside yt-dlp.
     */
    private fun executeExtractOnce(url: String, request: YoutubeDLRequest): String {
        val processId = "info-${System.nanoTime()}"
        val probeFailed = AtomicBoolean(false)
        val probe = Thread({
            val result = LookupSupport.probe(url)
            if (LookupSupport.probeFailed(result)) {
                probeFailed.set(true)
                // execute() registers the process id after start; retry briefly
                // so a fast DNS failure still stops yt-dlp.
                val deadline = System.currentTimeMillis() + 2_000
                while (System.currentTimeMillis() < deadline) {
                    val stopped = try { YoutubeDL.destroyProcessById(processId) } catch (_: Exception) { false }
                    if (stopped) break
                    try { Thread.sleep(40) } catch (_: InterruptedException) { break }
                }
            }
        }, "ss-probe").apply { isDaemon = true; start() }
        try {
            val out = YoutubeDL.execute(request, processId).out
            probe.interrupt()
            return out
        } catch (e: YoutubeDL.CanceledException) {
            if (probeFailed.get()) throw IllegalStateException(LookupSupport.unreachableMessage(url))
            throw e
        } catch (e: Throwable) {
            try { probe.join(400) } catch (_: InterruptedException) {}
            if (probeFailed.get() || LookupSupport.looksLikeUnreachable(e.message)) {
                throw IllegalStateException(LookupSupport.unreachableMessage(url))
            }
            throw e
        }
    }

    private fun infoFile(key: String): File {
        val dir = File(app.cacheDir, "phone_engine_info").apply { mkdirs() }
        return File(dir, "i${key.hashCode().toUInt()}.json")
    }

    /** Drop caption catalogs the preview never reads. Formats stay intact. */
    private fun slimInfo(out: String): String {
        val start = out.indexOf('{')
        if (start < 0) return out
        return try {
            val obj = JSONObject(out.substring(start))
            obj.remove("automatic_captions")
            obj.remove("subtitles")
            obj.remove("requested_formats")
            // Android JSONObject.toString() writes '/' as '\/'. Keep the saved
            // lookup readable by the same text searches the raw extract used.
            LookupSupport.unescapeJsonSolidus(obj.toString())
        } catch (_: Throwable) {
            LookupSupport.unescapeJsonSolidus(out.substring(start))
        }
    }

    private fun captionFile(key: String): File {
        val dir = File(app.cacheDir, "phone_engine_info").apply { mkdirs() }
        return File(dir, "c${key.hashCode().toUInt()}.json")
    }

    /** Keep one English caption URL from the full extract, before the catalogs are dropped. */
    private fun rememberCaptions(url: String, raw: String, keys: Collection<String>) {
        try {
            val start = raw.indexOf('{')
            if (start < 0) return
            val obj = JSONObject(raw.substring(start))
            val picked = pickCaption(obj.optJSONObject("subtitles"))
                ?: pickCaption(obj.optJSONObject("automatic_captions"))
                ?: return
            val text = LookupSupport.unescapeJsonSolidus(picked.toString())
            for (key in keys) captionFile(key).writeText(text)
        } catch (_: Throwable) {}
    }

    private fun pickCaption(catalog: JSONObject?): JSONObject? {
        if (catalog == null) return null
        val langs = catalog.keys().asSequence().toList()
        val lang = langs.firstOrNull { it == "en" || it.startsWith("en-") || it.startsWith("en.") } ?: return null
        val tracks = catalog.optJSONArray(lang) ?: return null
        var chosen: JSONObject? = null
        for (i in 0 until tracks.length()) {
            val track = tracks.optJSONObject(i) ?: continue
            val ext = track.optString("ext")
            if (track.optString("url").startsWith("http") && (ext == "vtt" || ext == "srt" || ext == "srv3" || chosen == null)) {
                chosen = track
                if (ext == "vtt" || ext == "srt") break
            }
        }
        val url = chosen?.optString("url").orEmpty()
        if (!url.startsWith("http")) return null
        return JSONObject().put("url", url).put("ext", chosen?.optString("ext") ?: "vtt")
    }

    private fun remember(url: String, out: String, raw: String = out) {
        try {
            val start = out.indexOf('{')
            if (start < 0) return
            val json = LookupSupport.unescapeJsonSolidus(out.substring(start))
            // The save is asked with the canonical /video/ link, even when the
            // paste was a short vm.tiktok.com link. Index every alias, including
            // the webpage URL inside Android-escaped JSON.
            val keys = LookupSupport.cacheKeys(url, json)
            rememberCaptions(url, raw, keys)
            val now = SystemClock.elapsedRealtime()
            for (key in keys) {
                val file = infoFile(key)
                file.writeText(json)
                infoCache[key] = now to file
            }
        } catch (_: Throwable) {}
    }

    /**
     * Public captions only. Writes one sidecar next to [beside] and never
     * throws into the download. A phone without the arm64 engine returns false.
     */
    private fun writeCaptions(url: String, beside: String): Boolean {
        if (!supported() || url.isBlank() || beside.isBlank()) return false
        val lower = url.lowercase()
        if (!lower.contains("youtube") && !lower.contains("youtu.be") && !lower.contains("tiktok")) return false
        val video = File(beside)
        if (!video.isFile) return false
        return try {
            if (writeCaptionFromCache(url, video)) {
                Log.i(TAG, "captions reused saved lookup")
                return true
            }
            prepare()
            val dir = File(app.cacheDir, "caps_" + System.nanoTime()).apply { mkdirs() }
            try {
                val request = YoutubeDLRequest(url)
                    .addOption("--skip-download")
                    .addOption("--write-subs")
                    .addOption("--write-auto-subs")
                    .addOption("--sub-langs", "en.*,en")
                    .addOption("--convert-subs", "srt")
                    .addOption("--no-playlist")
                    .addOption("--ignore-config")
                    .addOption("--no-warnings")
                    .addOption("--socket-timeout", "20")
                    .addOption("-o", File(dir, "cap.%(ext)s").absolutePath)
                if (isYouTube(url)) youtubeOptions(request, "web_embedded")
                YoutubeDL.execute(request)
                val sub = findCaption(dir) ?: return false
                val dest = File(video.parentFile, video.nameWithoutExtension + "." + sub.extension.lowercase())
                sub.copyTo(dest, overwrite = true)
                dest.isFile && dest.length() > 8
            } finally {
                dir.deleteRecursively()
            }
        } catch (_: Throwable) {
            false
        }
    }

    /** Download the caption URL saved with the lookup. False means fall back to yt-dlp. */
    private fun writeCaptionFromCache(url: String, video: File): Boolean {
        val sidecar = captionSidecar(url) ?: return false
        return try {
            val saved = JSONObject(sidecar.readText())
            val captionUrl = saved.optString("url")
            if (!captionUrl.startsWith("http")) return false
            if (!LookupSupport.streamsFresh("""{"formats":[{"url":"$captionUrl"}]}""", System.currentTimeMillis() / 1000)) {
                return false
            }
            val ext = saved.optString("ext").ifBlank { "vtt" }.lowercase()
            val dest = File(video.parentFile, video.nameWithoutExtension + "." + if (ext == "srt") "srt" else "vtt")
            val conn = (URL(captionUrl).openConnection() as HttpURLConnection).apply {
                connectTimeout = 8_000
                readTimeout = 15_000
                instanceFollowRedirects = true
            }
            try {
                if (conn.responseCode !in 200..299) return false
                conn.inputStream.use { input -> dest.outputStream().use { input.copyTo(it) } }
            } finally {
                conn.disconnect()
            }
            dest.isFile && dest.length() > 8
        } catch (_: Throwable) {
            false
        }
    }

    private fun captionSidecar(url: String): File? {
        captionFile(cacheKey(url)).takeIf { it.isFile }?.let { return it }
        val info = cachedInfo(url) ?: return null
        val json = try { info.readText() } catch (_: Throwable) { return null }
        for (key in LookupSupport.cacheKeys(url, json)) {
            captionFile(key).takeIf { it.isFile }?.let { return it }
        }
        return null
    }

    private fun findCaption(dir: File): File? {
        val files = dir.listFiles() ?: return null
        for (file in files) {
            if (file.isDirectory) {
                findCaption(file)?.let { return it }
            } else if (file.extension.lowercase() in setOf("srt", "vtt", "ass") && file.length() > 8) {
                return file
            }
        }
        return null
    }

    private fun isYouTube(url: String): Boolean {
        val u = url.lowercase()
        return u.contains("youtube.com/") || u.contains("youtu.be/") || u.contains("youtube-nocookie.com/")
    }

    private fun isBotCheck(message: String?): Boolean {
        val m = (message ?: "").lowercase()
        return m.contains("not a bot") || m.contains("sign in to confirm") ||
            m.contains("page needs to be reloaded") || m.contains("requested format is not available") ||
            m.contains("http error 403") || m.contains("po token")
    }

    /**
     * Player clients to try in order (Oct 2026). On flagged IPs YouTube answers
     * web, tv and android_vr with "confirm you're not a bot"; web_embedded still
     * returns full DASH formats with no login or PO token; mweb/android give 360p.
     * Signed in, the cookie-friendly web clients go first.
     */
    private fun clientSets(): List<String> {
        val sets = mutableListOf<String>()
        prefs().getString(LAST_CLIENT, null)?.let { sets += it }
        if (YouTubeLogin.signedIn(app)) sets += "default,web_safari"
        // One client per attempt: a combined set makes yt-dlp query each in
        // turn, which took 34 s on the phone even when the first one worked.
        sets += listOf("web_embedded", "android_vr", "tv_simply", "default", "mweb", "android")
        val now = System.currentTimeMillis()
        val all = sets.distinct()
        return all.filter { prefs().getLong(SLOW_PREFIX + it, 0L) < now }.ifEmpty { all }
    }

    /** Optional aria2c next to the unpacked engine. Missing binary keeps yt-dlp's native downloader. */
    private fun aria2cBinary(): File? {
        val names = listOf(
            File(app.filesDir, "aria2c"),
            File(app.applicationInfo.nativeLibraryDir, "aria2c"),
            File(app.applicationInfo.nativeLibraryDir, "libaria2c.so"),
        )
        return names.firstOrNull { it.isFile && it.canExecute() }
    }

    private const val LAST_CLIENT = "yt_last_client"
    private const val SLOW_PREFIX = "yt_slow2_" // v2: ignores marks a network outage set
    private const val SLOW_MS = 15_000L
    private fun prefs() = app.getSharedPreferences("phone_engine", Context.MODE_PRIVATE)

    /** At least one format with a picture (an all-audio or empty list is a refusal). */
    private fun hasVideo(json: String): Boolean =
        Regex(""""vcodec":\s*"(?!none")[^"]+"""").containsMatchIn(json)

    private fun youtubeOptions(request: YoutubeDLRequest, clients: String?) {
        if (clients != null) {
            request.addOption("--extractor-args", "youtube:player_client=$clients;skip=translated_subs")
        } else {
            request.addOption("--extractor-args", "youtube:skip=translated_subs")
        }
        YouTubeLogin.cookieFile(app)?.let { request.addOption("--cookies", it.absolutePath) }
        // Keep yt-dlp's cache (player JS and solved n/sig challenges) between
        // runs; without it every YouTube run re-downloads and re-solves the
        // player in QuickJS (about 35 s on this phone).
        request.addOption("--cache-dir", File(app.filesDir, "yt-dlp-cache").absolutePath)
        // yt-dlp keeps its preprocessed-player cache off by default, so QuickJS
        // re-parses the whole player on every run. A tiny plugin turns it on.
        jscPluginDir()?.let { request.addOption("--plugin-dirs", it) }
    }

    private const val JSC_PLUGIN = "# SocialSave: reuse the preprocessed YouTube player between runs.\n" +
        "from yt_dlp.extractor.youtube.jsc._builtin.ejs import EJSBaseJCP\n" +
        "EJSBaseJCP._ENABLE_PREPROCESSED_PLAYER_CACHE = True\n"

    @Volatile private var jscPlugin: String? = null
    private fun jscPluginDir(): String? = jscPlugin ?: try {
        // --plugin-dirs needs yt-dlp 2025.02 or newer.
        val v = YoutubeDL.version(app) ?: ""
        if (v < "2025.02") return null
        val root = File(app.filesDir, "yt-dlp-plugins")
        val file = File(root, "socialsave/yt_dlp_plugins/extractor/ss_jsc.py")
        if (!file.exists() || file.readText() != JSC_PLUGIN) {
            file.parentFile?.mkdirs()
            file.writeText(JSC_PLUGIN)
        }
        root.absolutePath.also { jscPlugin = it }
    } catch (e: Throwable) { Log.w(TAG, "jsc plugin: ${e.message}"); null }

    /** No network: every client would fail the same way, so stop and blame nothing. */
    private fun isNetworkError(message: String?): Boolean = LookupSupport.looksLikeUnreachable(message)

    /** Runs [work] with each client set until one gets past the bot check. */
    private fun <T> withClients(url: String, work: (String?) -> T): T {
        if (!isYouTube(url)) return work(null)
        var last: Throwable? = null
        for (clients in clientSets()) {
            val t0 = SystemClock.elapsedRealtime()
            try {
                val value = work(clients)
                prefs().edit().putString(LAST_CLIENT, clients).apply()
                return value
            } catch (e: YoutubeDL.CanceledException) { throw e }
            catch (e: Throwable) {
                val ms = SystemClock.elapsedRealtime() - t0
                val timedOut = (e.message ?: "").contains("timed out", true)
                Log.w(TAG, "youtube client $clients failed after ${ms}ms: ${(e.message ?: e.javaClass.simpleName).lines().lastOrNull { it.isNotBlank() }?.take(160)}")
                if (isNetworkError(e.message)) throw e
                if (prefs().getString(LAST_CLIENT, null) == clients) prefs().edit().remove(LAST_CLIENT).apply()
                // A client that fails slowly is skipped for a day.
                if (ms > SLOW_MS || timedOut) prefs().edit().putLong(SLOW_PREFIX + clients, System.currentTimeMillis() + 86_400_000L).apply()
                if (!isBotCheck(e.message) && !timedOut) throw e
                last = e
            }
        }
        throw last ?: IllegalStateException("YouTube refused every client")
    }

    private fun selector(formatId: String, url: String): String =
        LookupSupport.selector(formatId, url)

    private fun start(id: String, url: String, formatId: String) {
        if (id.isEmpty() || url.isEmpty()) throw IllegalArgumentException("Missing link")
        val dir = File(File(app.cacheDir, "phone_engine"), id)
        dir.deleteRecursively()
        dir.mkdirs()
        val job = Job(id, dir)
        jobs[id] = job
        pool.execute {
            try {
                prepare()
                val cached = cachedInfo(url, requireFreshStreams = true)
                var done = false
                if (cached != null) {
                    // Reuse the analyze result: no second extraction.
                    Log.i(TAG, "download reused saved lookup")
                    try {
                        fetch(job, dir, url, formatId, null, cached)
                        done = true
                    } catch (e: YoutubeDL.CanceledException) { throw e }
                    catch (e: Throwable) {
                        if (job.state == "cancelled") throw e
                        Log.w(TAG, "load-info-json failed, extracting again: ${(e.message ?: e.javaClass.simpleName).lines().lastOrNull { it.isNotBlank() }?.take(200)}")
                        forget(url)
                    }
                } else {
                    Log.i(TAG, "download cache miss: ${cacheMissReason(url)}")
                }
                if (!done) {
                    try {
                        withClients(url) { clients -> fetch(job, dir, url, formatId, clients, null) }
                    } catch (e: YoutubeDL.CanceledException) {
                        throw e
                    } catch (e: Throwable) {
                        if (job.state == "cancelled") throw e
                        if (!LookupSupport.isTikTok(url) || !LookupSupport.looksLikeHttp403(e.message)) throw e
                        Log.w(TAG, "TikTok 403 on download, retrying once")
                        try { Thread.sleep(1_200) } catch (_: InterruptedException) {}
                        withClients(url) { clients -> fetch(job, dir, url, formatId, clients, null) }
                    }
                }
                if (job.state == "cancelled") return@execute
                val file = dir.listFiles()
                    ?.filter { it.isFile && !it.name.endsWith(".part") && !it.name.endsWith(".ytdl") }
                    ?.maxByOrNull { it.length() }
                    ?: throw IllegalStateException("The engine finished but no file was saved.")
                job.path = file.absolutePath
                job.state = "ready"
            } catch (e: YoutubeDL.CanceledException) {
                job.state = "cancelled"
                dir.deleteRecursively()
            } catch (e: Throwable) {
                if (job.state == "cancelled") { dir.deleteRecursively(); return@execute }
                job.error = cleanError(e.message ?: e.javaClass.simpleName)
                job.state = "failed"
                dir.deleteRecursively()
            }
        }
    }

    private fun fetch(job: Job, dir: File, url: String, formatId: String, clients: String?, infoJson: File?) {
                if (job.state == "cancelled") return
                dir.listFiles()?.forEach { it.deleteRecursively() }
                val request = YoutubeDLRequest(if (infoJson != null) emptyList() else listOf(url))
                    .addOption("--no-playlist")
                    .addOption("--ignore-config")
                    .addOption("--newline")
                    .addOption("--progress")
                    .addOption("--print", "before_dl:SSPLAN|%(format_id)s|%(requested_formats.0.filesize)s|%(requested_formats.1.filesize)s|%(filesize)s")
                    .addOption("--no-simulate")
                    .addOption("--no-quiet")
                    .addOption("--progress-template", "download:SSBYTES|%(info.format_id)s|%(progress.downloaded_bytes)s|%(progress.total_bytes)s|%(progress.speed)s|%(progress.status)s")
                    .addOption("--no-part")
                    .addOption("--retries", 3)
                    .addOption("--fragment-retries", 3)
                    .addOption("--socket-timeout", 25)
                    // HLS/DASH fragments in parallel. Matches the server and PC engine.
                    .addOption("--concurrent-fragments", 16)
                    // Fixed 256 KB reads so progress arrives in steady steps
                    // (yt-dlp otherwise doubles its read size: 1, 2, 4 MB...).
                    .addOption("--buffer-size", "256K")
                    .addOption("--no-resize-buffer")
                aria2cBinary()?.let { bin ->
                    request.addOption("--downloader", "aria2c")
                    request.addOption("--downloader-location", bin.parent ?: bin.absolutePath)
                    request.addOption("--downloader-args", "aria2c:-x16 -s16 -k1M -j16 --file-allocation=none --summary-interval=0 --max-tries=3")
                }
                request.addOption("-f", selector(formatId, url))
                request.addOption("-o", File(dir, "media.%(ext)s").absolutePath)
                if (infoJson != null) request.addOption("--load-info-json", infoJson.absolutePath)
                if (formatId == "tiktok") request.addOption("-S", "res:1080,fps:30,vcodec:h264,acodec:aac")
            // Same height in H.264 beats AV1/VP9: the phone has no AV1 chip, so an AV1 pick makes "TikTok-ready" a slow software decode.
            else if (formatId != "original" && !formatId.startsWith("audio")) request.addOption("-S", "res,fps,vcodec:h264,acodec:aac")
                youtubeOptions(request, clients)
                when (formatId) {
                    "audio" -> request.addOption("-x").addOption("--audio-format", "m4a")
                    "audio-mp3" -> request.addOption("-x").addOption("--audio-format", "mp3").addOption("--audio-quality", "0")
                    else -> request
                        .addOption("--merge-output-format", "mp4")
                        .addOption("--remux-video", "mp4")
                        .addOption("--postprocessor-args", "ffmpeg:-movflags +faststart")
                }
                job.tracker.reset()
                YoutubeDL.execute(request, job.id) { _, eta, line ->
                    // Combine measured stream bytes and track postprocessing separately.
                    job.tracker.line(line)
                    job.eta = eta
                }
    }

    /** yt-dlp's stderr is long; keep the ERROR line people can act on. */
    private fun cleanError(raw: String): String {
        if (raw.lowercase().contains("not a bot") || raw.lowercase().contains("sign in to confirm")) {
            return if (YouTubeLogin.signedIn(app))
                "YouTube asked this phone to prove it isn't a bot, even signed in. Tap Sign in to YouTube to sign in again, then Retry."
            else "YouTube asked this phone to prove it isn't a bot. Tap Sign in to YouTube, then Retry."
        }
        if (raw.contains("can't be reached from this network")) {
            return raw.lines().first { it.contains("can't be reached from this network") }.trim().take(300)
        }
        if (LookupSupport.looksLikeUnreachable(raw)) {
            return "This site can't be reached from this network. Check the connection or try another network, then tap Retry."
        }
        if (LookupSupport.looksLikeHttp403(raw) && raw.contains("TikTok", ignoreCase = true)) {
            return LookupSupport.tiktokForbiddenMessage()
        }
        val line = raw.lines().lastOrNull { it.contains("ERROR:") } ?: raw.lines().firstOrNull { it.isNotBlank() } ?: raw
        return line.substringAfter("ERROR:").trim().take(300)
    }
}
