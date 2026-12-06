// SPDX-License-Identifier: BSL-1.0
// What the library takes from <string.h> where there is no C library -
// wasm32-freestanding, a browser build - each of which the compiler's own
// runtime supplies there.
#ifndef FXMEM_FREESTANDING_STRING_H
#define FXMEM_FREESTANDING_STRING_H
#include <stddef.h>
void *memcpy(void *to, const void *from, size_t size);
void *memmove(void *to, const void *from, size_t size);
void *memset(void *to, int byte, size_t size);
int memcmp(const void *a, const void *b, size_t size);
size_t strlen(const char *text);
#endif
