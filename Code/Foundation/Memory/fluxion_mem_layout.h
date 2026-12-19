// SPDX-License-Identifier: MIT OR Apache-2.0
#ifndef FLUXION_MEM_LAYOUT_H
#define FLUXION_MEM_LAYOUT_H
#include "fluxion_mem.h"
/* Shared alignment primitives, also translated for Zig constant evaluation. */
static inline int32_t fm_valid_alignment(size_t a) { return a && !(a & (a - 1)); }
static inline int32_t fm_forward(size_t *out, size_t value, size_t a) {
    if (!out || !fm_valid_alignment(a) || a - 1 > SIZE_MAX - value)
        return 0;
    *out = (value + a - 1) & ~(a - 1);
    return 1;
}
static inline size_t fm_backward(size_t value, size_t a) {
    return fm_valid_alignment(a) ? value & ~(a - 1) : 0;
}
static inline int32_t fm_is_aligned(size_t value, size_t a) {
    return fm_valid_alignment(a) && !(value & (a - 1));
}
static inline int32_t fm_padding(size_t *out, size_t value, size_t a) {
    size_t n;
    if (!out || !fm_forward(&n, value, a))
        return 0;
    *out = n - value;
    return 1;
}
#endif
