// SPDX-License-Identifier: MIT OR Apache-2.0
// What the library takes from <stdio.h> where there is no C library -
// wasm32-freestanding, a browser build: formatted text, which
// Implementation/freestanding/format.c supplies there.
#ifndef FX_MEM_FREESTANDING_STDIO_H
#define FX_MEM_FREESTANDING_STDIO_H
#include <stdarg.h>
#include <stddef.h>
int snprintf(char *out, size_t cap, const char *format, ...);
int vsnprintf(char *out, size_t cap, const char *format, va_list args);
#endif
