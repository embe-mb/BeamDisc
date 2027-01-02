// For edge264-mvc: aligned_alloc() is in Android 9 and newer only.
#pragma once
#ifndef _GNU_SOURCE
#define _GNU_SOURCE // as its own files do, before any header
#endif
#include <stdlib.h>
#if defined(__ANDROID__) && __ANDROID_API__ < 28
static inline void *aligned_alloc_any(size_t alignment, size_t size)
{
    void *p = NULL;
    return posix_memalign(&p, alignment, size) ? NULL : p;
}
#define aligned_alloc aligned_alloc_any
#endif
