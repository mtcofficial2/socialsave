#include <jni.h>
#include <GLES2/gl2.h>
#include <GLES2/gl2ext.h>
#include "cadence.h"

extern "C" JNIEXPORT jboolean JNICALL
Java_com_socialsave_social_1save_NativeVideo_redundant(JNIEnv*, jobject, jlong pts, jlong next) {
    return video::redundant(pts, next);
}

// The encoder EGL context is current only on the conversion thread.
// Store the fitted positions and rotated UVs once per context. No pixel
// data crosses JNI and no global GL objects are shared between videos.
extern "C" JNIEXPORT jboolean JNICALL
Java_com_socialsave_social_1save_NativeVideo_configure(
    JNIEnv* env, jobject, jint width, jint height, jint program,
    jint position, jint uv, jobject vertices, jobject coords) {
    if (width <= 0 || height <= 0 || program <= 0 || position < 0 || uv < 0 ||
        env->GetDirectBufferCapacity(vertices) < 16 || env->GetDirectBufferCapacity(coords) < 16)
        return JNI_FALSE;
    auto* p = env->GetDirectBufferAddress(vertices);
    auto* t = env->GetDirectBufferAddress(coords);
    if (!p || !t) return JNI_FALSE;
    GLuint buffer = 0;
    glGenBuffers(1, &buffer);
    if (!buffer) return JNI_FALSE;
    constexpr GLsizeiptr bytes = 16 * sizeof(GLfloat);
    glBindBuffer(GL_ARRAY_BUFFER, buffer);
    glBufferData(GL_ARRAY_BUFFER, 2 * bytes, nullptr, GL_STATIC_DRAW);
    glBufferSubData(GL_ARRAY_BUFFER, 0, bytes, p);
    glBufferSubData(GL_ARRAY_BUFFER, bytes, bytes, t);
    glVertexAttribPointer(position, 4, GL_FLOAT, GL_FALSE, 0, nullptr);
    glVertexAttribPointer(uv, 4, GL_FLOAT, GL_FALSE, 0, reinterpret_cast<void*>(bytes));
    glEnableVertexAttribArray(position);
    glEnableVertexAttribArray(uv);
    glBindBuffer(GL_ARRAY_BUFFER, 0);
    // FitSurface owns a dedicated EGL context. Its destruction frees the VBO.
    glViewport(0, 0, width, height);
    glClearColor(0, 0, 0, 1);
    glUseProgram(program);
    glActiveTexture(GL_TEXTURE0);
    return glGetError() == GL_NO_ERROR;
}

extern "C" JNIEXPORT jboolean JNICALL
Java_com_socialsave_social_1save_NativeVideo_draw(
    JNIEnv* env, jobject, jint texture, jint uniform, jfloatArray matrix) {
    if (!matrix || env->GetArrayLength(matrix) != 16 || uniform < 0) return JNI_FALSE;
    GLfloat transform[16];
    env->GetFloatArrayRegion(matrix, 0, 16, transform);
    if (env->ExceptionCheck()) return JNI_FALSE;
    glClear(GL_COLOR_BUFFER_BIT);
    glBindTexture(GL_TEXTURE_EXTERNAL_OES, texture);
    glUniformMatrix4fv(uniform, 1, GL_FALSE, transform);
    glDrawArrays(GL_TRIANGLE_STRIP, 0, 4);
    return glGetError() == GL_NO_ERROR;
}
