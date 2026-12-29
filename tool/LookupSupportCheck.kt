import com.socialsave.social_save.LookupSupport

fun check(cond: Boolean, message: String) {
    if (!cond) error(message)
}

fun main() {
    val watch = "https://www.youtube.com/watch?v=jNQXAC9IVRw&si=abc"
    val short = "https://youtu.be/jNQXAC9IVRw"
    val shorts = "https://youtube.com/shorts/jNQXAC9IVRw"
    check(LookupSupport.cacheKey(watch) == "yt:jNQXAC9IVRw", "youtube watch key")
    check(LookupSupport.cacheKey(short) == LookupSupport.cacheKey(watch), "youtu.be matches watch")
    check(LookupSupport.cacheKey(shorts) == "yt:jNQXAC9IVRw", "shorts key")

    val ig = "https://www.instagram.com/reel/DhOSVkhhZvK/?igsh=xyz"
    val ig2 = "https://instagram.com/p/DhOSVkhhZvK/"
    check(LookupSupport.cacheKey(ig) == "ig:DhOSVkhhZvK", "instagram reel")
    check(LookupSupport.cacheKey(ig2) == LookupSupport.cacheKey(ig), "instagram p matches reel")

    val fb = "https://www.facebook.com/reel/2062114021845443/"
    val fbWatch = "https://facebook.com/watch/?v=2062114021845443&fbclid=1"
    check(LookupSupport.cacheKey(fb) == "fb:2062114021845443", "facebook reel")
    check(LookupSupport.cacheKey(fbWatch) == LookupSupport.cacheKey(fb), "facebook watch matches reel")

    val x = "https://x.com/NASA/status/2042840027109957758"
    val tw = "https://twitter.com/NASA/status/2042840027109957758?s=20"
    check(LookupSupport.cacheKey(x) == "x:2042840027109957758", "x status")
    check(LookupSupport.cacheKey(tw) == LookupSupport.cacheKey(x), "twitter matches x")

    val tt = "https://www.tiktok.com/@tiktok/video/7724477482014887199"
    check(LookupSupport.cacheKey(tt) == "tt:7724477482014887199", "tiktok id")

    // Android JSONObject.toString() escapes '/', which used to hide the id
    // from the tiktok regex and make the save miss the lookup cache.
    val shortPaste = "https://vm.tiktok.com/ZMabcdef/"
    val canonical = "https://www.tiktok.com/@kojja.kabaayamedia/video/7724626524195818804"
    val rawLookup = """{"id":"7724626524195818804","extractor":"TikTok","webpage_url":"$canonical","original_url":"$shortPaste","formats":[{"url":"https://v16.tiktok.com/video/tos/abc/?expire=1893456000","vcodec":"h264"}]}"""
    val androidLookup = rawLookup.replace("/", "\\/")
    val oldTiktokId = Regex("""/(?:video|photo|v)/(\d{8,})""")
    check(!rawLookup.contains("\\/"), "fixture starts unescaped")
    check(androidLookup.contains("\\/video\\/"), "android fixture escaped")
    check(oldTiktokId.find(rawLookup) != null, "old regex finds raw json id")
    check(oldTiktokId.find(androidLookup) == null, "old regex misses android escaped json")
    check(oldTiktokId.find(shortPaste) == null, "short link has no id")
    check(LookupSupport.tiktokVideoId(rawLookup) == "7724626524195818804", "raw json id")
    check(LookupSupport.tiktokVideoId(androidLookup) == "7724626524195818804", "android escaped json id")
    check(LookupSupport.unescapeJsonSolidus(androidLookup).contains("/video/7724626524195818804"), "unescape solidus")
    check(
        LookupSupport.unescapeJsonSolidus("""{"title":"keep \\/ slash"}""") == """{"title":"keep \\/ slash"}""",
        "literal backslash-slash stays",
    )
    val shortKeys = LookupSupport.cacheKeys(shortPaste, androidLookup)
    check(shortKeys.contains("tt:7724626524195818804"), "short link indexed by id")
    check(LookupSupport.cacheKey(canonical) in shortKeys, "download canonical key is stored")
    check(LookupSupport.cacheKey(shortPaste) in shortKeys, "short paste key is stored")
    check(LookupSupport.streamsFresh(androidLookup, 1_700_000_000L), "escaped format url still fresh")
    val fbShare = "https://fb.watch/abc123/"
    val fbAndroid = """{"webpage_url":"https://www.facebook.com/reel/2062114021845443/"}""".replace("/", "\\/")
    check(
        LookupSupport.cacheKeys(fbShare, fbAndroid).contains("fb:2062114021845443"),
        "facebook share indexed by webpage",
    )

    val portrait = LookupSupport.selector("1080p", "https://www.youtube.com/shorts/bCb0TGkGGaM")
    check(!portrait.contains("[height<=1080]/[width<=1080]"), "portrait selector is not a bare filter alternative")
    check(portrait.contains("bv*[width<=1080]"), "portrait selector accepts width")
    check(portrait.contains("bv*[height<=1080]"), "portrait selector still accepts height")
    check(LookupSupport.selector("original", tt) == "bv*+ba/b", "original selector stays")
    check(LookupSupport.looksLikeHttp403("[TikTok] 1: Unable to download webpage: HTTP Error 403: Forbidden"), "tiktok 403 text")
    check(LookupSupport.isTikTok(tt), "tiktok host")

    val now = 1_700_000_000L
    check(LookupSupport.streamsFresh("""{"formats":[{"url":"https://x/v?expire=${now + 3600}"}]}""", now), "fresh expire")
    check(!LookupSupport.streamsFresh("""{"formats":[{"url":"https://x/v?expire=${now + 30}"}]}""", now), "soon expire")
    check(!LookupSupport.streamsFresh("""{"formats":[{"url":"https://x/v?expire=${now - 10}"}]}""", now), "past expire")
    check(LookupSupport.streamsFresh("""{"title":"no urls"}""", now), "no expiry stamps")
    val formatFresh = """{"formats":[{"url":"https://x/v?expire=${now + 3600}"}],"automatic_captions":{"en":[{"url":"https://x/c?expire=${now - 10}"}]}}"""
    check(LookupSupport.streamsFresh(formatFresh, now), "caption expiry ignored")
    val formatStale = """{"formats":[{"url":"https://x/v?expire=${now + 30}"}],"thumbnails":[{"url":"https://x/t?expire=${now + 99999}"}]}"""
    check(!LookupSupport.streamsFresh(formatStale, now), "format expiry counted")
    val oe = (now + 3600).toString(16)
    check(LookupSupport.streamsFresh("""{"formats":[{"url":"https://x/v?oe=$oe"}]}""", now), "fresh oe")

    check(LookupSupport.siteName("https://www.facebook.com/reel/1") == "Facebook", "facebook name")
    check(
        LookupSupport.unreachableMessage("https://www.facebook.com/reel/1").startsWith("Facebook can't be reached"),
        "facebook message",
    )
    check(LookupSupport.looksLikeUnreachable("Network is unreachable"), "unreachable text")
    check(LookupSupport.looksLikeUnreachable("Connection to www.facebook.com timed out (connect timeout=25.0)"), "connect timeout")
    check(!LookupSupport.looksLikeUnreachable("Sign in to confirm you're not a bot"), "bot check is not unreachable")

    val local = LookupSupport.probe("https://127.0.0.1:1/")
    check(local == LookupSupport.Probe.UNREACHABLE || local == LookupSupport.Probe.SKIP, "closed local port")

    println("LookupSupportCheck: all passed")
}
