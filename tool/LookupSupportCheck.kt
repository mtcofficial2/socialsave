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
