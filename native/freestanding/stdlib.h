// SPDX-License-Identifier: BSL-1.0
// What the library takes from <stdlib.h> where there is no C library -
// wasm32-freestanding, a browser build: the heap, which native/zig/
// freestanding.zig supplies there from the page's memory.
#ifndef FXMEM_FREESTANDING_STDLIB_H
#define FXMEM_FREESTANDING_STDLIB_H
#include <stddef.h>
void *malloc(size_t size);
void *calloc(size_t count, size_t size);
void *realloc(void *pointer, size_t size);
void free(void *pointer);
#endif
