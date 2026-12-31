package com.socialsave.social_save

import java.nio.FloatBuffer

internal object NativeVideo {
    val available = try {
        System.loadLibrary("socialsave_video")
        true
    } catch (_: LinkageError) {
        false
    }

    external fun redundant(pts: Long, next: Long): Boolean
    external fun configure(width: Int, height: Int, program: Int, position: Int, uv: Int,
                           vertices: FloatBuffer, coords: FloatBuffer): Boolean
    external fun draw(texture: Int, uniform: Int, matrix: FloatArray): Boolean
}
