#include <jni.h>
#include <string.h>
#include <sys/utsname.h>

#if !defined(__ANDROID__) || !defined(__aarch64__)
#error "Expected an Android AArch64 target"
#endif

_Static_assert(sizeof(void *) == 8, "Expected a 64-bit process");

// Enforce the host architecture as well as the packaged ABI, even under native translation.
JNIEXPORT jint JNICALL JNI_OnLoad(JavaVM *vm, void *reserved) {
    (void)reserved;
    struct utsname host;
    if (uname(&host) != 0 ||
        (strcmp(host.machine, "aarch64") != 0 && strcmp(host.machine, "arm64") != 0)) {
        return JNI_ERR;
    }
    JNIEnv *env = NULL;
    if ((*vm)->GetEnv(vm, (void **)&env, JNI_VERSION_1_6) != JNI_OK) return JNI_ERR;
    return JNI_VERSION_1_6;
}
