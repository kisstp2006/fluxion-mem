// SPDX-License-Identifier: BSL-1.0
#include <stdlib.h>
void *fxmem_web_alloc(size_t size) { return malloc(size ? size : 1); }
void fxmem_web_free(void *pointer) { free(pointer); }
