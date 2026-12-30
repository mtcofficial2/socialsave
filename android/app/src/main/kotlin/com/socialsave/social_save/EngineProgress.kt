package com.socialsave.social_save

/** One atomic reading per event. An unknown stream size means no overall percent. */
class EngineProgress {
    private data class Part(var received: Long = 0, var total: Long = 0)
    private val parts = mutableMapOf<String, Part>()
    @Volatile var value = 0.0; private set
    private var downloaded = 0L
    private var total = 0L
    private var speed = 0.0
    private var phase = "downloading"

    @Synchronized
    fun snapshot() = mapOf("progress" to value, "downloaded_bytes" to downloaded,
        "total_bytes" to total, "speed" to speed, "phase" to phase)

    @Synchronized
    fun reset() {
        parts.clear()
        downloaded = 0L
        total = 0L
        speed = 0.0
        value = 0.0
        phase = "downloading"
    }

    private fun String.bytes() = (toLongOrNull() ?: 0L).coerceAtLeast(0L)

    @Synchronized
    fun line(raw: String) {
        val line = raw.trim()
        val f = line.split('|')
        when {
            f.size == 5 && f[0] == "SSPLAN" -> {
                reset()
                val ids = f[1].split('+')
                ids.forEachIndexed { index, id ->
                    val length = when {
                        ids.size == 1 -> f[4].bytes()
                        index < 2 -> f[index + 2].bytes()
                        else -> 0L
                    }
                    parts[id] = Part(total = length)
                }
            }
            f.size == 6 && f[0] == "SSBYTES" -> {
                if (parts.isEmpty()) parts[""] = Part()
                val part = parts.getOrPut(f[1]) { Part() }
                part.received = f[2].bytes()
                if (f[3].bytes() > 0) part.total = f[3].bytes()
                if (f[5] == "finished" && part.received > 0) part.total = part.received
                speed = f[4].toDoubleOrNull()?.takeIf { it.isFinite() && it > 0 && f[5] != "finished" } ?: 0.0
                downloaded = parts.values.sumOf { it.received }
                total = if (parts.values.all { it.total > 0 && it.received <= it.total })
                    parts.values.sumOf { it.total } else 0L
                value = if (total > 0) (downloaded.toDouble() / total).coerceIn(0.0, 0.99) else 0.0
                phase = "downloading"
            }
            line.startsWith("[Merger]") || line.startsWith("[ExtractAudio]") ||
            line.startsWith("[VideoRemuxer]") || line.startsWith("[VideoConvertor]") ||
            line.startsWith("[Fixup") || line.startsWith("[ffmpeg]") -> {
                phase = "merging"
                speed = 0.0
            }
        }
    }
}
