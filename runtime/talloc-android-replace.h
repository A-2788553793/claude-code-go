/* Minimal libc portability header for talloc 2.5.0 on Android API 28+.
 * talloc.c is unmodified. All used libc calls exist in Android bionic.
 * Upstream lib/replace is not linked: it is only needed on older Unix ports.
 */
#pragma once
#include <assert.h>
#include <errno.h>
#include <inttypes.h>
#include <limits.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <stdarg.h>
#include <string.h>
#include <sys/types.h>
#include <unistd.h>
#define _PUBLIC_ __attribute__((visibility("default")))
#define HAVE_INTPTR_T 1
#define HAVE_CONSTRUCTOR_ATTRIBUTE 1
#define HAVE_SYS_AUXV_H 1
#define HAVE_GETAUXVAL 1
#define HAVE_VA_COPY 1
/* C23 memset_explicit is absent in API 28 bionic; preserve its non-elidable contract. */
#define memset_explicit ccg_memset_explicit
static inline void *ccg_memset_explicit(void *dst, int value, size_t length) {
    volatile unsigned char *p = (volatile unsigned char *)dst;
    while (length--) *p++ = (unsigned char)value;
    return dst;
}
#define TALLOC_BUILD_VERSION_MAJOR 2
#define TALLOC_BUILD_VERSION_MINOR 5
#define TALLOC_BUILD_VERSION_RELEASE 0
#ifndef MIN
#define MIN(a,b) ((a) < (b) ? (a) : (b))
#endif
