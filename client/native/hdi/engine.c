// The script engine for HD DVD menus: QuickJS behind four functions.
//
// A disc's script is untrusted. It gets the language itself and one function,
// __host(name, json), which the app answers. Nothing here reaches files, the
// network, the system or other libraries (quickjs-libc is left out), memory
// and stack are capped, and a script that runs too long is stopped.

#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#ifdef _WIN32
#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#define API __declspec(dllexport)
#else
#include <time.h>
#define API __attribute__((visibility("default")))
#endif

#include "quickjs-amalgam.c"

// Answers a call from the script. The result comes from bdhdi_alloc() and is
// freed here; NULL is null.
typedef char *(*host_fn)(int64_t id, const char *name, const char *json);

typedef struct {
    JSRuntime *rt;
    JSContext *ctx;
    host_fn host;
    int64_t id;
    int64_t until; // ms; 0: not running
    int depth;
} Engine;

static int64_t now_ms(void)
{
#ifdef _WIN32
    return (int64_t)GetTickCount64();
#else
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (int64_t)t.tv_sec * 1000 + t.tv_nsec / 1000000;
#endif
}

static int too_long(JSContext *ctx, void *opaque)
{
    Engine *e = opaque;
    return e->until && now_ms() > e->until;
}

static JSValue call_host(JSContext *ctx, JSValueConst self, int argc, JSValueConst *argv)
{
    Engine *e = JS_GetContextOpaque(ctx);
    if (argc < 2)
        return JS_UNDEFINED;
    const char *name = JS_ToCString(ctx, argv[0]);
    const char *json = name ? JS_ToCString(ctx, argv[1]) : NULL;
    if (!json) {
        JS_FreeCString(ctx, name);
        return JS_EXCEPTION;
    }
    char *r = e->host(e->id, name, json);
    JS_FreeCString(ctx, name);
    JS_FreeCString(ctx, json);
    if (!r)
        return JS_NULL;
    JSValue v = JS_NewString(ctx, r);
    free(r);
    return v;
}

API void *bdhdi_alloc(int64_t n)
{
    return n > 0 && n < (64 << 20) ? malloc((size_t)n) : NULL;
}

API void bdhdi_free(void *p)
{
    free(p);
}

API void *bdhdi_new(int64_t id, host_fn host, int64_t memory)
{
    Engine *e = calloc(1, sizeof(*e));
    if (!e)
        return NULL;
    e->id = id;
    e->host = host;
    e->rt = JS_NewRuntime();
    if (!e->rt) {
        free(e);
        return NULL;
    }
    JS_SetMemoryLimit(e->rt, (size_t)memory);
    JS_SetMaxStackSize(e->rt, 256 * 1024);
    JS_SetInterruptHandler(e->rt, too_long, e);
    JSContext *c = e->ctx = JS_NewContextRaw(e->rt);
    if (!c || JS_AddIntrinsicBaseObjects(c) || JS_AddIntrinsicDate(c) || JS_AddIntrinsicEval(c) ||
        JS_AddIntrinsicRegExp(c) || JS_AddIntrinsicJSON(c) || JS_AddIntrinsicProxy(c)) {
        if (c)
            JS_FreeContext(c);
        JS_FreeRuntime(e->rt);
        free(e);
        return NULL;
    }
    JS_SetContextOpaque(c, e);
    JSValue g = JS_GetGlobalObject(c);
    JS_SetPropertyStr(c, g, "__host", JS_NewCFunction(c, call_host, "__host", 2));
    JS_FreeValue(c, g);
    return e;
}

// Run a script. The answer (free it with bdhdi_free) starts with '=' and is
// followed by the value as a string, or with '!' and what went wrong.
API char *bdhdi_run(void *engine, const char *code, int64_t len, const char *file, int64_t ms)
{
    Engine *e = engine;
    JSContext *c = e->ctx;
    // Called again while a script waits for the host: the outer limit stands.
    if (!e->depth++) {
        JS_UpdateStackTop(e->rt);
        e->until = now_ms() + ms;
    }
    JSValue v = JS_Eval(c, code, (size_t)len, file, JS_EVAL_TYPE_GLOBAL);
    char tag = '=';
    const char *s = NULL, *stack = NULL;
    if (JS_IsException(v)) {
        tag = '!';
        // Turning the error into text can run the script's own code: a little
        // more time for that, still limited.
        e->until = now_ms() + 100;
        JS_FreeValue(c, v);
        v = JS_GetException(c);
        s = JS_ToCString(c, v);
        if (JS_IsError(v)) {
            JSValue st = JS_GetPropertyStr(c, v, "stack");
            stack = JS_ToCString(c, st);
            JS_FreeValue(c, st);
        }
    } else {
        s = JS_ToCString(c, v);
    }
    size_t a = s ? strlen(s) : 0, b = stack ? strlen(stack) : 0;
    char *out = malloc(a + b + 3);
    if (out) {
        out[0] = tag;
        if (a)
            memcpy(out + 1, s, a);
        out[1 + a] = b ? '\n' : 0;
        if (b)
            memcpy(out + 2 + a, stack, b);
        out[a + b + 2] = 0;
    }
    if (s)
        JS_FreeCString(c, s);
    if (stack)
        JS_FreeCString(c, stack);
    JS_FreeValue(c, v);
    // Nothing may be left pending for the next script.
    JS_FreeValue(c, JS_GetException(c));
    if (!--e->depth)
        e->until = 0;
    return out;
}

API void bdhdi_close(void *engine)
{
    Engine *e = engine;
    if (!e || e->depth)
        return;
    JS_FreeContext(e->ctx);
    JS_FreeRuntime(e->rt);
    free(e);
}
