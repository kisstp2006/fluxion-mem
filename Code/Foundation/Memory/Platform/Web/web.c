// SPDX-License-Identifier: MIT OR Apache-2.0
#include <stdlib.h>
void *fx_mem_web_alloc(size_t size) { return malloc(size ? size : 1); }
void fx_mem_web_free(void *pointer) { free(pointer); }
