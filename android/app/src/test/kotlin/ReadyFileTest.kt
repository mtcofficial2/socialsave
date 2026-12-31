package com.socialsave.social_save

import java.io.File
import java.nio.file.Files

// Standalone JVM regression test. Compile with ReadyFile.kt and run ReadyFileTestKt.
fun main() {
    val root = Files.createTempDirectory("ready-test").toFile()
    fun stage(parent: File = root) = File.createTempFile("out", ".mp4", parent).apply { writeText("verified") }
    val original = File(root, "example.MP4").apply { writeText("original") }
    try {
        val first = publishReady(original, stage(), "TikTok", { false }) { _, _ -> false }!!
        check(first.name == "example - TikTok ready.mp4" && first.readText() == "verified")
        first.writeText("existing")
        val second = publishReady(original, stage(), "TikTok", { false }) { _, _ -> throw SecurityException() }!!
        check(second.name == "example - TikTok ready (2).mp4" && first.readText() == "existing")
        val other = File(root, "Movies").apply { mkdir() }
        check(publishReady(original, stage(other), "TikTok", { false })!!.parentFile == other)
        val pending = stage()
        var checks = 0
        check(publishReady(original, pending, "Shorts", { ++checks >= 3 }) { _, _ -> false } == null)
        check(!pending.exists() && !File(root, "example - Shorts ready.mp4").exists())
        check(original.readText() == "original")
        val mkv = File(root, "example.mkv").apply { writeText("mkv") }
        File(root, "example.mp4").apply { if (!exists()) writeText("original") }
        check(publishReady(mkv, stage(), "Reels", { false })!!.name == "example - Reels ready.mp4")
        check(mkv.readText() == "mkv" && original.readText() == "original")
        check(publishReady(original, stage(), "TikTok", { false }) == original)
        check(original.readText() == "verified")
        println("ReadyFile regression checks passed")
    } finally {
        root.deleteRecursively()
    }
}
