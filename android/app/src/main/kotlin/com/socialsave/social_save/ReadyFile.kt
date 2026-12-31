package com.socialsave.social_save

import java.io.File

/** Publish only a verified file. A failed replacement can be a scoped storage denial. */
internal fun publishReady(
    source: File, staged: File, label: String, stopped: () -> Boolean,
    replace: (File, File) -> Boolean = { from, to -> from.renameTo(to) },
): File? {
    val sameFolder = source.parentFile == staged.parentFile
    val mp4 = source.extension.equals("mp4", ignoreCase = true)
    fun reserve(target: File): Boolean {
        if (!target.createNewFile()) return false
        var saved = false
        try {
            saved = !stopped() && staged.renameTo(target)
            return saved
        } finally {
            if (!saved) target.delete()
        }
    }
    try {
        if (stopped()) return null
        if (sameFolder && mp4 && source.canWrite() &&
            runCatching { replace(staged, source) }.getOrDefault(false)) return source
        if (sameFolder && !mp4) {
            val target = File(source.parentFile, source.nameWithoutExtension + ".mp4")
            if (reserve(target)) {
                runCatching { source.delete() }
                return target
            }
        }
        val stem = source.nameWithoutExtension.take(60).trimEnd { it.isHighSurrogate() }
        for (index in 1..100) {
            if (stopped()) return null
            val suffix = if (index == 1) "" else " ($index)"
            val target = File(staged.parentFile, "$stem - $label ready$suffix.mp4")
            if (reserve(target)) return target
        }
    } catch (_: Exception) {
        return null
    } finally {
        staged.delete()
    }
    return null
}
