// The test app's glue: starts Java, and drives libmpv.
#include <jni.h>
#include <dlfcn.h>
#include <fcntl.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <mpv/client.h>

#define FN(name) JNIEXPORT JNICALL Java_app_beamdisc_javatest_Native_##name
extern int mpv_lavc_set_java_vm(void *vm);

void FN(setenv)(JNIEnv *e, jclass c, jstring k, jstring v)
{
    const char *a = (*e)->GetStringUTFChars(e, k, 0), *b = (*e)->GetStringUTFChars(e, v, 0);
    setenv(a, b, 1);
    (*e)->ReleaseStringUTFChars(e, k, a);
    (*e)->ReleaseStringUTFChars(e, v, b);
}

// Everything this process prints goes to a file.
void FN(output)(JNIEnv *e, jclass c, jstring path)
{
    const char *p = (*e)->GetStringUTFChars(e, path, 0);
    int fd = open(p, O_WRONLY | O_CREAT | O_APPEND, 0600);
    if (fd >= 0) {
        dup2(fd, 1);
        dup2(fd, 2);
        close(fd);
        setvbuf(stdout, NULL, _IOLBF, 0);
        setvbuf(stderr, NULL, _IOLBF, 0);
    }
    (*e)->ReleaseStringUTFChars(e, path, p);
}

struct start { char *lib, *cls; char **opt; int n; };

/* libbluray's classes log through this. The player isn't there to give it. */
static void JNICALL log_line(JNIEnv *e, jclass c, jboolean error, jstring file, jint line, jstring msg)
{
    const char *m = msg ? (*e)->GetStringUTFChars(e, msg, NULL) : NULL;
    printf("  log: %s\n", m ? m : "?");
    if (m)
        (*e)->ReleaseStringUTFChars(e, msg, m);
}

static void *run(void *arg)
{
    struct start *s = arg;
    printf("dlopen %s\n", s->lib);
    void *h = dlopen(s->lib, RTLD_LAZY);
    if (!h) {
        printf("FAIL dlopen: %s\n", dlerror());
        return NULL;
    }
    jint (*create)(JavaVM **, void **, void *) = dlsym(h, "JNI_CreateJavaVM");
    JavaVMOption o[64] = {0};
    for (int i = 0; i < s->n; i++) {
        printf("  %s\n", s->opt[i]);
        o[i].optionString = s->opt[i];
    }
    JavaVMInitArgs args = {.version = JNI_VERSION_1_6, .nOptions = s->n, .options = o};
    JavaVM *vm = NULL;
    JNIEnv *e = NULL;
    printf("JNI_CreateJavaVM...\n");
    int r = create(&vm, (void **)&e, &args);
    printf("JNI_CreateJavaVM: %d\n", r);
    if (r || !e) {
        printf("FAIL create\n");
        return NULL;
    }
    jclass lg = (*e)->FindClass(e, "org/videolan/Logger");
    if (lg) {
        const JNINativeMethod n = {"logN", "(ZLjava/lang/String;ILjava/lang/String;)V", (void *)log_line};
        (*e)->RegisterNatives(e, lg, &n, 1);
    }
    (*e)->ExceptionClear(e);
    jclass c = (*e)->FindClass(e, s->cls);
    jmethodID m = c ? (*e)->GetStaticMethodID(e, c, "run", "()V") : NULL;
    if (m)
        (*e)->CallStaticVoidMethod(e, c, m);
    if ((*e)->ExceptionCheck(e)) {
        (*e)->ExceptionDescribe(e);
        printf("FAIL exception\n");
    } else if (m) {
        printf("PASS java\n");
    }
    (*vm)->DetachCurrentThread(vm);
    // A player leaves Java running: the process ends with it.
    return NULL;
}

void FN(java)(JNIEnv *e, jclass c, jstring lib, jobjectArray opts, jstring cls)
{
    struct start s = {0};
    const char *t = (*e)->GetStringUTFChars(e, lib, 0);
    s.lib = strdup(t);
    (*e)->ReleaseStringUTFChars(e, lib, t);
    t = (*e)->GetStringUTFChars(e, cls, 0);
    s.cls = strdup(t);
    (*e)->ReleaseStringUTFChars(e, cls, t);
    s.n = (*e)->GetArrayLength(e, opts);
    if (s.n > 64)
        s.n = 64;
    s.opt = calloc(s.n + 1, sizeof(char *));
    for (int i = 0; i < s.n; i++) {
        jstring j = (*e)->GetObjectArrayElement(e, opts, i);
        t = (*e)->GetStringUTFChars(e, j, 0);
        s.opt[i] = strdup(t);
        (*e)->ReleaseStringUTFChars(e, j, t);
        (*e)->DeleteLocalRef(e, j);
    }
    pthread_t th;
    pthread_attr_t a;
    pthread_attr_init(&a);
    pthread_attr_setstacksize(&a, 4 << 20);
    pthread_create(&th, &a, run, &s);
    pthread_join(th, NULL);
}

static mpv_handle *mpv;

static void *events(void *arg)
{
    for (;;) {
        mpv_event *ev = mpv_wait_event(arg, -1);
        if (ev->event_id == MPV_EVENT_SHUTDOWN)
            return NULL;
        if (ev->event_id == MPV_EVENT_END_FILE) {
            mpv_event_end_file *f = ev->data;
            printf("mpv: end of file, reason %d, error %s\n", f->reason, mpv_error_string(f->error));
        }
    }
}

static pthread_t evt;

jint FN(mpvCreate)(JNIEnv *e, jclass c, jobjectArray opts, jobject surface)
{
    JavaVM *vm;
    (*e)->GetJavaVM(e, &vm);
    mpv_lavc_set_java_vm(vm);
    mpv = mpv_create();
    if (!mpv)
        return -100;
    int n = (*e)->GetArrayLength(e, opts);
    for (int i = 0; i + 1 < n; i += 2) {
        jstring a = (*e)->GetObjectArrayElement(e, opts, i), b = (*e)->GetObjectArrayElement(e, opts, i + 1);
        const char *k = (*e)->GetStringUTFChars(e, a, 0), *v = (*e)->GetStringUTFChars(e, b, 0);
        int r = mpv_set_option_string(mpv, k, v);
        if (r < 0)
            printf("mpv option %s: %s\n", k, mpv_error_string(r));
        (*e)->ReleaseStringUTFChars(e, a, k);
        (*e)->ReleaseStringUTFChars(e, b, v);
    }
    int64_t wid = (int64_t)(intptr_t)(*e)->NewGlobalRef(e, surface);
    mpv_set_option(mpv, "wid", MPV_FORMAT_INT64, &wid);
    int r = mpv_initialize(mpv);
    if (r >= 0)
        pthread_create(&evt, NULL, events, mpv);
    return r;
}

jint FN(mpvCommand)(JNIEnv *e, jclass c, jobjectArray args)
{
    const char *a[16] = {0};
    jstring j[16];
    int n = (*e)->GetArrayLength(e, args);
    if (n > 15)
        n = 15;
    for (int i = 0; i < n; i++) {
        j[i] = (*e)->GetObjectArrayElement(e, args, i);
        a[i] = (*e)->GetStringUTFChars(e, j[i], 0);
    }
    int r = mpv_command(mpv, a);
    for (int i = 0; i < n; i++)
        (*e)->ReleaseStringUTFChars(e, j[i], a[i]);
    return r;
}

jstring FN(mpvGet)(JNIEnv *e, jclass c, jstring name)
{
    const char *k = (*e)->GetStringUTFChars(e, name, 0);
    char *v = mpv_get_property_string(mpv, k);
    (*e)->ReleaseStringUTFChars(e, name, k);
    jstring s = v ? (*e)->NewStringUTF(e, v) : NULL;
    mpv_free(v);
    return s;
}

void FN(mpvDestroy)(JNIEnv *e, jclass c)
{
    mpv_command_string(mpv, "quit");
    pthread_join(evt, NULL);
    mpv_terminate_destroy(mpv);
    mpv = NULL;
}
