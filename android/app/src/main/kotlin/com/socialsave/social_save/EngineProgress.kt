package com.socialsave.social_save

/**
 * One smooth, never-decreasing progress value for an on-phone save (same
 * rules as the desktop engine's ProgressTracker in backend/internal/providers).
 *
 * yt-dlp reports each stream separately: a merged 1080p save goes 0-100% for
 * the video, restarts at 0% for the audio, then sits silent while ffmpeg
 * merges. This folds the streams into one 0..0.99 value with real bytes and
 * speed. Merge has no reliable percentage, so [phase] is "merging".
 */
class EngineProgress {
    @Volatile var value = 0.0; private set
    @Volatile var downloaded = 0L; private set
    @Volatile var total = 0L; private set
    @Volatile var speed = 0.0; private set
    @Volatile var phase = "downloading"; private set
    @Volatile var unquantified = false; private set

    private var streams = 1
    private var index = -1
    private var pct = 0.0
    private var curTotal = 0L
    private var doneBytes = 0L
    private var expectedTotal = 0L
    private val totals = mutableListOf<Long>()

    private val formats = Regex("""Downloading \d+ format\(s\): (\S+)""")
    private val percent = Regex("""^\[download\]\s+([0-9.]+)% of\s+~?\s*([0-9.]+)\s*([KMGT]i?B|B)(?:.*? at\s+([0-9.]+)\s*([KMGT]i?B|B)/s)?""")
    private val percentOnly = Regex("""^\[download\]\s+([0-9.]+)%""")
    private val post = Regex("""^\[(Merger|ExtractAudio|VideoRemuxer|VideoConvertor|Fixup[A-Za-z0-9]*|ffmpeg)\]""")

    fun setExpectedTotal(n: Long) {
        if (n > 0) expectedTotal = n
    }

    private fun bytes(number: String, unit: String): Long {
        val v = number.toDoubleOrNull() ?: return 0
        val mult = when (unit.removeSuffix("B").removeSuffix("i")) {
            "K" -> 1024.0; "M" -> 1024.0 * 1024; "G" -> 1024.0 * 1024 * 1024; "T" -> 1024.0 * 1024 * 1024 * 1024
            else -> 1.0
        }
        return (v * mult).toLong()
    }

    private fun ensureTotals() {
        while (totals.size < streams) totals.add(0)
        if (index >= 0) while (totals.size <= index) totals.add(0)
    }

    private fun downloadShare(): Pair<Double, Boolean> {
        val n = if (streams < 1) 1 else streams
        if (index < 0) return 0.0 to false
        ensureTotals()
        if (index < totals.size && curTotal > 0) totals[index] = curTotal

        val sizes = LongArray(n) { i -> if (i < totals.size) totals[i] else 0L }
        var knownSum = 0L
        var knownN = 0
        var unknown = 0
        for (sz in sizes) {
            if (sz > 0) {
                knownSum += sz
                knownN++
            } else unknown++
        }

        var got = doneBytes
        if (curTotal > 0) got += (pct * curTotal).toLong()
        else if (pct > 0 && index < n && sizes[index] > 0) got += (pct * sizes[index]).toLong()

        var estimated = knownSum
        if (unknown > 0 && knownN > 0) {
            val avg = knownSum / knownN
            estimated = if (n == 2 && sizes[0] > 0 && sizes[1] <= 0) sizes[0] + sizes[0] / 10
            else knownSum + avg * unknown
        }
        if (expectedTotal > estimated) estimated = expectedTotal

        if (estimated > 0 && (got > 0 || pct > 0)) {
            if (got <= 0 && curTotal <= 0) {
                return (((index + pct) / n) * 0.96).coerceIn(0.0, 0.96) to true
            }
            return ((got.toDouble() / estimated) * 0.96).coerceIn(0.0, 0.96) to true
        }
        if (pct > 0) return (((index + pct) / n) * 0.96).coerceIn(0.0, 0.96) to true
        return 0.0 to false
    }

    @Synchronized
    fun line(raw: String) {
        val line = raw.trim()
        if (line.isEmpty()) return
        formats.find(line)?.let {
            streams = it.groupValues[1].count { c -> c == '+' } + 1
            ensureTotals()
            return
        }
        if (line.startsWith("[download] Destination:")) {
            if (index >= 0) {
                doneBytes += when {
                    curTotal > 0 -> curTotal
                    index < totals.size && totals[index] > 0 -> totals[index]
                    else -> 0
                }
            }
            index++
            if (index >= streams) streams = index + 1
            pct = 0.0
            curTotal = 0
            ensureTotals()
            return
        }
        if (line.startsWith("[download]") && line.contains("has already been downloaded")) {
            pct = 1.0
            val (share, quantified) = downloadShare()
            value = minOf(maxOf(value, share), 0.99)
            unquantified = !quantified
            return
        }
        val m = percent.find(line)
        if (m != null) {
            if (index < 0) index = 0
            pct = ((m.groupValues[1].toDoubleOrNull() ?: 0.0) / 100.0).coerceIn(0.0, 1.0)
            val t = bytes(m.groupValues[2], m.groupValues[3])
            if (t > 0) curTotal = t
            if (m.groupValues[4].isNotEmpty()) speed = bytes(m.groupValues[4], m.groupValues[5]).toDouble()
            val (share, quantified) = downloadShare()
            value = minOf(maxOf(value, share), 0.99)
            downloaded = maxOf(downloaded, doneBytes + (pct * curTotal).toLong())
            total = maxOf(total, doneBytes + curTotal)
            if (expectedTotal > total) total = expectedTotal
            phase = "downloading"
            unquantified = !quantified
            return
        }
        val only = percentOnly.find(line)
        if (only != null && line.startsWith("[download]")) {
            if (index < 0) index = 0
            pct = ((only.groupValues[1].toDoubleOrNull() ?: 0.0) / 100.0).coerceIn(0.0, 1.0)
            val (share, quantified) = downloadShare()
            value = minOf(maxOf(value, share), 0.99)
            phase = "downloading"
            unquantified = !quantified && curTotal <= 0
            return
        }
        if (post.containsMatchIn(line)) {
            if (phase != "merging") {
                val (share, _) = downloadShare()
                value = minOf(maxOf(value, share), 0.99)
            }
            phase = "merging"
            speed = 0.0
            unquantified = true
            if (total > 0) downloaded = total
        }
    }
}
