// SPDX-License-Identifier: MIT OR Apache-2.0
#include "fluxion_mem.h"
#include "fluxion_mem_layout.h"
#include <stdlib.h>
#include <string.h>
#include <stdio.h>
#include <stdarg.h>
#include <limits.h>
#ifndef FX_MEM_POISON
#define FX_MEM_POISON 0
#endif
#define GRAN _Alignof(fx_mem_node)
#define MIN_BLOCK sizeof(fx_mem_node)
static void poison(void *p, size_t n, int byte) {
    if (FX_MEM_POISON && n)
        memset(p, byte, n);
}
static size_t maximum(size_t a, size_t b) { return a > b ? a : b; }
static int add(size_t a, size_t b, size_t *out) {
    if (b > SIZE_MAX - a)
        return 0;
    *out = a + b;
    return 1;
}
static int multiply(size_t a, size_t b, size_t *out) {
    if (a && b > SIZE_MAX / a)
        return 0;
    *out = a * b;
    return 1;
}
uint32_t fx_mem_abi_version(void) { return FX_MEM_ABI_VERSION; }
int32_t fx_mem_poison_enabled(void) { return FX_MEM_POISON != 0; }
int32_t fx_mem_valid_alignment(size_t a) { return fm_valid_alignment(a); }
int32_t fx_mem_forward(size_t *out, size_t value, size_t a) { return fm_forward(out, value, a); }
size_t fx_mem_backward(size_t value, size_t a) { return fm_backward(value, a); }
int32_t fx_mem_is_aligned(size_t value, size_t a) { return fm_is_aligned(value, a); }
int32_t fx_mem_padding(size_t *out, size_t value, size_t a) { return fm_padding(out, value, a); }
size_t fx_mem_stricter(size_t a, size_t b) {
    return fx_mem_valid_alignment(a) && fx_mem_valid_alignment(b) ? maximum(a, b) : 0;
}
int32_t fx_mem_owns(const void *p, size_t n, const void *q) {
    uintptr_t a = (uintptr_t)p, b = (uintptr_t)q;
    return b >= a && b - a < n;
}
int32_t fx_mem_owns_slice(const void *p, size_t n, const void *q, size_t size) {
    uintptr_t a = (uintptr_t)p, b = (uintptr_t)q;
    return b >= a && b - a <= n && size <= n - (b - a);
}
size_t fx_mem_format_size(char *out, size_t cap, size_t n) {
    const char *units[] = {"B", "KiB", "MiB", "GiB", "TiB"};
    double value = (double)n;
    size_t u = 0;
    int count;
    while (value >= 1024 && u < 4) {
        value /= 1024;
        u++;
    }
    if (n < 1024)
        count = snprintf(out, cap, "%zu B", n);
    else
        count = snprintf(out, cap, "%.1f %s", value, units[u]);
    return count < 0 ? 0 : (size_t)count;
}
void fx_mem_arena_init(fx_mem_arena *out, void *p, size_t n) { *out = (fx_mem_arena){p, n, 0, 0}; }
void *fx_mem_arena_alloc(fx_mem_arena *s, size_t n, size_t a) {
    size_t skip;
    if (!s || !s->buffer || s->used > s->capacity ||
        !fx_mem_padding(&skip, (uintptr_t)s->buffer + s->used, a) || skip > s->capacity - s->used ||
        n > s->capacity - s->used - skip)
        return NULL;
    size_t start = s->used + skip;
    s->used = start + n;
    s->high_water = maximum(s->high_water, s->used);
    return s->buffer + start;
}
int32_t fx_mem_arena_is_last(const fx_mem_arena *s, const void *p, size_t n) {
    return fx_mem_owns_slice(s->buffer, s->used, p, n) &&
           (uintptr_t)p - (uintptr_t)s->buffer == s->used - n;
}
int32_t fx_mem_arena_resize(fx_mem_arena *s, void *p, size_t old, size_t n) {
    if (!fx_mem_owns_slice(s->buffer, s->used, p, old))
        return 0;
    if (!fx_mem_arena_is_last(s, p, old))
        return n <= old;
    size_t offset = (uintptr_t)p - (uintptr_t)s->buffer;
    if (n > s->capacity - offset)
        return 0;
    s->used = offset + n;
    s->high_water = maximum(s->high_water, s->used);
    return 1;
}
int32_t fx_mem_arena_free(fx_mem_arena *s, void *p, size_t n) {
    if (!fx_mem_owns_slice(s->buffer, s->used, p, n))
        return 0;
    if (fx_mem_arena_is_last(s, p, n)) {
        poison(p, n, 0xA5);
        s->used -= n;
    }
    return 1;
}
void fx_mem_arena_restore(fx_mem_arena *s, size_t mark) {
    if (mark < s->used) {
        poison(s->buffer + mark, s->used - mark, 0xA5);
        s->used = mark;
    }
}
void fx_mem_arena_reset(fx_mem_arena *s) { fx_mem_arena_restore(s, 0); }
void fx_mem_stack_init(fx_mem_stack *out, void *p, size_t n) {
    *out = (fx_mem_stack){p, n, 0, 0, 0, 0};
}
void *fx_mem_stack_alloc(fx_mem_stack *s, uint32_t side, size_t n, size_t a) {
    if (!s->buffer || side > 1 || !fx_mem_valid_alignment(a) || s->front_used > s->capacity ||
        s->back_used > s->capacity - s->front_used)
        return NULL;
    size_t base = (uintptr_t)s->buffer, remaining = s->capacity - s->front_used - s->back_used;
    if (side == FX_MEM_FRONT) {
        size_t skip;
        if (!fx_mem_padding(&skip, base + s->front_used, a) || skip > remaining ||
            n > remaining - skip)
            return NULL;
        size_t start = s->front_used + skip;
        s->front_used = start + n;
        s->front_high_water = maximum(s->front_high_water, s->front_used);
        return s->buffer + start;
    }
    if (n > remaining)
        return NULL;
    size_t start = fx_mem_backward(base + s->capacity - s->back_used - n, a);
    if (start < base + s->front_used)
        return NULL;
    s->back_used = base + s->capacity - start;
    s->back_high_water = maximum(s->back_high_water, s->back_used);
    return (void *)start;
}
static int stack_last(const fx_mem_stack *s, uint32_t side, const void *p, size_t n) {
    if (side == FX_MEM_FRONT)
        return fx_mem_owns_slice(s->buffer, s->front_used, p, n) &&
               (uintptr_t)p - (uintptr_t)s->buffer == s->front_used - n;
    return side == FX_MEM_BACK &&
           (uintptr_t)p == (uintptr_t)s->buffer + s->capacity - s->back_used && n <= s->back_used;
}
int32_t fx_mem_stack_resize(fx_mem_stack *s, uint32_t side, void *p, size_t old, size_t n) {
    if (side > 1 || !fx_mem_owns_slice(s->buffer, s->capacity, p, old))
        return 0;
    if (!stack_last(s, side, p, old) || side == FX_MEM_BACK)
        return n <= old;
    size_t offset = (uintptr_t)p - (uintptr_t)s->buffer;
    if (offset > s->capacity - s->back_used || n > s->capacity - s->back_used - offset)
        return 0;
    s->front_used = offset + n;
    s->front_high_water = maximum(s->front_high_water, s->front_used);
    return 1;
}
int32_t fx_mem_stack_free(fx_mem_stack *s, uint32_t side, void *p, size_t n) {
    if (side > 1 || !fx_mem_owns_slice(s->buffer, s->capacity, p, n))
        return 0;
    if (stack_last(s, side, p, n)) {
        poison(p, n, 0x5A);
        if (side == FX_MEM_FRONT)
            s->front_used -= n;
        else
            s->back_used = s->capacity - ((uintptr_t)p - (uintptr_t)s->buffer) - n;
    }
    return 1;
}
void fx_mem_stack_restore(fx_mem_stack *s, uint32_t side, size_t mark) {
    if (side == FX_MEM_FRONT && mark < s->front_used) {
        poison(s->buffer + mark, s->front_used - mark, 0x5A);
        s->front_used = mark;
    } else if (side == FX_MEM_BACK && mark < s->back_used) {
        poison(s->buffer + s->capacity - s->back_used, s->back_used - mark, 0x5A);
        s->back_used = mark;
    }
}
void fx_mem_stack_reset(fx_mem_stack *s, uint32_t side) { fx_mem_stack_restore(s, side, 0); }
int32_t fx_mem_stack_side_of(const fx_mem_stack *s, const void *p, size_t n) {
    if (!fx_mem_owns_slice(s->buffer, s->capacity, p, n))
        return -1;
    return (uintptr_t)p - (uintptr_t)s->buffer < s->front_used ? FX_MEM_FRONT : FX_MEM_BACK;
}
static int block_for(size_t n, size_t *out) {
    size_t rounded;
    if (!fx_mem_forward(&rounded, n, GRAN))
        return 0;
    *out = maximum(MIN_BLOCK, rounded);
    return 1;
}
void fx_mem_free_list_init_aligned(fx_mem_free_list *out, void *p, size_t n) {
    *out = (fx_mem_free_list){p, n, NULL, 0, 0};
    size_t usable = fx_mem_backward(n, GRAN);
    if (usable >= MIN_BLOCK) {
        out->first = p;
        out->first->size = usable;
        out->first->next = NULL;
    }
}
void fx_mem_free_list_init(fx_mem_free_list *out, void *p, size_t n) {
    size_t skip;
    if (!fx_mem_padding(&skip, (uintptr_t)p, GRAN)) {
        *out = (fx_mem_free_list){NULL, 0, NULL, 0, 0};
        return;
    }
    if (skip > n) {
        *out = (fx_mem_free_list){(uint8_t *)((uintptr_t)p + skip), 0, NULL, 0, 0};
        return;
    }
    size_t usable = fx_mem_backward(n - skip, GRAN);
    if (usable < MIN_BLOCK)
        usable = 0;
    fx_mem_free_list_init_aligned(out, (void *)((uintptr_t)p + skip), usable);
}
void fx_mem_free_list_reset(fx_mem_free_list *s) {
    poison(s->buffer, s->capacity, 0xF7);
    fx_mem_free_list next;
    fx_mem_free_list_init_aligned(&next, s->buffer, s->capacity);
    next.high_water = s->high_water;
    *s = next;
}
size_t fx_mem_free_list_capacity(const fx_mem_free_list *s) {
    size_t usable = fx_mem_backward(s->capacity, GRAN);
    return usable >= MIN_BLOCK ? usable : 0;
}
size_t fx_mem_free_list_free_bytes(const fx_mem_free_list *s) {
    size_t total = 0;
    for (fx_mem_node *n = s->first; n; n = n->next)
        total += n->size;
    return total;
}
size_t fx_mem_free_list_largest(const fx_mem_free_list *s) {
    size_t largest = 0;
    for (fx_mem_node *n = s->first; n; n = n->next)
        largest = maximum(largest, n->size);
    return largest;
}
size_t fx_mem_free_list_blocks(const fx_mem_free_list *s) {
    size_t count = 0;
    for (fx_mem_node *n = s->first; n; n = n->next)
        count++;
    return count;
}
int32_t fx_mem_free_list_verify(const fx_mem_free_list *s) {
    uintptr_t start = (uintptr_t)s->buffer, prev = start;
    size_t total = 0;
    for (fx_mem_node *n = s->first; n; n = n->next) {
        uintptr_t p = (uintptr_t)n;
        if (p < prev || !fx_mem_is_aligned(p, GRAN) ||
            !fx_mem_owns_slice(s->buffer, s->capacity, n, MIN_BLOCK))
            return 0;
        if (n->size < MIN_BLOCK || !fx_mem_is_aligned(n->size, GRAN) ||
            !fx_mem_owns_slice(s->buffer, s->capacity, n, n->size))
            return 0;
        if (p == prev && prev != start)
            return 0;
        prev = p + n->size;
        if (!add(total, n->size, &total))
            return 0;
    }
    size_t cap = fx_mem_free_list_capacity(s);
    return total <= cap && s->used == cap - total;
}
/* The finger: a free block of the list to start a walk from instead of the
   first one, the last block a call touched - NULL, or kept exact by every
   call that changes the list. It moves no block: what any call returns, and
   the list it leaves, are the same with or without it. Each walk is made in
   two calls (with a finger and without): one copy apiece, specialised, rather
   than a call on the hot path. */
static FX_ALWAYS_INLINE void *free_list_alloc(fx_mem_free_list *s, size_t n, size_t a, fx_mem_node **finger) {
    size_t want;
    if (!fx_mem_valid_alignment(a) || !block_for(n, &want))
        return NULL;
    a = maximum(a, GRAN);
    fx_mem_node *prev = NULL;
    for (fx_mem_node *node = s->first; node; prev = node, node = node->next) {
        size_t address = (uintptr_t)node, payload;
        if (!fx_mem_forward(&payload, address, a))
            continue;
        if (payload != address && payload - address < MIN_BLOCK) {
            size_t from;
            if (!add(address, MIN_BLOCK, &from) || !fx_mem_forward(&payload, from, a))
                continue;
        }
        size_t front = payload - address;
        if (front > node->size || want > node->size - front)
            continue;
        size_t back = node->size - front - want;
        if (back && back < MIN_BLOCK)
            continue;
        fx_mem_node *after = node->next, *tail = NULL;
        if (back) {
            tail = (fx_mem_node *)(payload + want);
            tail->size = back;
            tail->next = after;
        }
        if (front) {
            node->size = front;
            node->next = tail ? tail : after;
        } else {
            if (prev)
                prev->next = tail ? tail : after;
            else
                s->first = tail ? tail : after;
        }
        if (finger)
            *finger = front ? node : prev;
        s->used += want;
        s->high_water = maximum(s->high_water, s->used);
        return (void *)payload;
    }
    return NULL;
}
void *fx_mem_free_list_alloc(fx_mem_free_list *s, size_t n, size_t a) {
    return free_list_alloc(s, n, a, NULL);
}
void *fx_mem_free_list_alloc_near(fx_mem_free_list *s, size_t n, size_t a, fx_mem_node **finger) {
    return free_list_alloc(s, n, a, finger);
}
/* The free blocks either side of address: the walk from the finger when that
   is before it, else from the first. */
static FX_ALWAYS_INLINE void neighbours(const fx_mem_free_list *s, uintptr_t address, fx_mem_node **finger,
                       fx_mem_node **prev_out, fx_mem_node **next_out) {
    fx_mem_node *prev = NULL, *next = s->first;
    if (finger && *finger && (uintptr_t)*finger < address) {
        prev = *finger;
        next = prev->next;
    }
    while (next && (uintptr_t)next < address) {
        prev = next;
        next = next->next;
    }
    *prev_out = prev;
    *next_out = next;
}
static FX_ALWAYS_INLINE int release_block(fx_mem_free_list *s, uintptr_t address, size_t size,
                         fx_mem_node **finger) {
    if (!fx_mem_is_aligned(address, GRAN) || size < MIN_BLOCK || !fx_mem_is_aligned(size, GRAN) ||
        size > s->used || !fx_mem_owns_slice(s->buffer, s->capacity, (void *)address, size))
        return 0;
    fx_mem_node *prev, *next;
    neighbours(s, address, finger, &prev, &next);
    if ((prev && prev->size > address - (uintptr_t)prev) ||
        (next && size > (uintptr_t)next - address))
        return 0;
    poison((void *)address, size, 0xF7);
    fx_mem_node *node = (fx_mem_node *)address;
    node->size = size;
    node->next = next;
    if (prev)
        prev->next = node;
    else
        s->first = node;
    s->used -= size;
    if (next && address + size == (uintptr_t)next) {
        node->size += next->size;
        node->next = next->next;
    }
    if (prev && (uintptr_t)prev + prev->size == address) {
        prev->size += node->size;
        prev->next = node->next;
        node = prev;
    }
    if (finger)
        *finger = node;
    return 1;
}
int32_t fx_mem_free_list_free(fx_mem_free_list *s, void *p, size_t n) {
    size_t size;
    return block_for(n, &size) && release_block(s, (uintptr_t)p, size, NULL);
}
int32_t fx_mem_free_list_free_near(fx_mem_free_list *s, void *p, size_t n, fx_mem_node **finger) {
    size_t size;
    return block_for(n, &size) && release_block(s, (uintptr_t)p, size, finger);
}
static FX_ALWAYS_INLINE int32_t free_list_resize(fx_mem_free_list *s, void *p, size_t old_len, size_t new_len,
                                fx_mem_node **finger) {
    size_t old, n;
    if (!block_for(old_len, &old) || !block_for(new_len, &n) ||
        !fx_mem_owns_slice(s->buffer, s->capacity, p, old))
        return 0;
    if (n == old)
        return 1;
    uintptr_t address = (uintptr_t)p;
    if (n < old) {
        size_t tail = old - n;
        return tail >= MIN_BLOCK && release_block(s, address + n, tail, finger);
    }
    size_t extra = n - old;
    uintptr_t after = address + old;
    fx_mem_node *prev, *node;
    neighbours(s, after, finger, &prev, &node);
    if (!node || (uintptr_t)node != after || node->size < extra)
        return 0;
    size_t left = node->size - extra;
    if (left && left < MIN_BLOCK)
        return 0;
    fx_mem_node *node_next = node->next, *replacement = node_next;
    if (left) {
        replacement = (fx_mem_node *)(after + extra);
        replacement->size = left;
        replacement->next = node_next;
    }
    if (prev)
        prev->next = replacement;
    else
        s->first = replacement;
    if (finger)
        *finger = prev;
    s->used += extra;
    s->high_water = maximum(s->high_water, s->used);
    return 1;
}
int32_t fx_mem_free_list_resize(fx_mem_free_list *s, void *p, size_t old_len, size_t new_len) {
    return free_list_resize(s, p, old_len, new_len, NULL);
}
int32_t fx_mem_free_list_resize_near(fx_mem_free_list *s, void *p, size_t old_len, size_t new_len,
                                    fx_mem_node **finger) {
    return free_list_resize(s, p, old_len, new_len, finger);
}
static uint32_t pool_link(const fx_mem_pool *s, uint32_t i) {
    uint32_t link;
    memcpy(&link, s->slots + (size_t)i * s->stride + s->link_offset, sizeof(link));
    return link;
}
static void set_link(fx_mem_pool *s, uint32_t i, uint32_t link) {
    memcpy(s->slots + (size_t)i * s->stride + s->link_offset, &link, sizeof(link));
}
int32_t fx_mem_pool_layout(size_t *stride, size_t *link, size_t size, size_t a) {
    size_t end;
    if (!stride || !link || !size || !fx_mem_valid_alignment(a) ||
        !fx_mem_forward(link, size, _Alignof(uint32_t)) || !add(*link, sizeof(uint32_t), &end))
        return 0;
    return fx_mem_forward(stride, end, maximum(a, _Alignof(uint32_t)));
}
int32_t fx_mem_pool_init(fx_mem_pool *out, void *slots, size_t count, size_t stride, size_t size,
                        size_t value_off, size_t link_off) {
    size_t bytes;
    if (count > FX_MEM_IN_USE || !size || !stride || value_off > stride ||
        size > stride - value_off || link_off > stride || sizeof(uint32_t) > stride - link_off ||
        !multiply(stride, count, &bytes) || (!slots && count) ||
        (value_off < link_off + sizeof(uint32_t) && link_off < value_off + size))
        return 0;
    *out = (fx_mem_pool){slots, count, stride, size, value_off, link_off, FX_MEM_NONE, 0, 0};
    fx_mem_pool_reset(out);
    return 1;
}
void fx_mem_pool_reset(fx_mem_pool *s) {
    poison(s->slots, s->capacity * s->stride, 0xD0);
    s->first_free = FX_MEM_NONE;
    for (size_t i = s->capacity; i > 0;) {
        --i;
        set_link(s, (uint32_t)i, s->first_free);
        s->first_free = (uint32_t)i;
    }
    s->live = 0;
}
uint32_t fx_mem_pool_create(fx_mem_pool *s) {
    uint32_t i = s->first_free;
    if (i == FX_MEM_NONE || i >= s->capacity)
        return FX_MEM_NONE;
    s->first_free = pool_link(s, i);
    set_link(s, i, FX_MEM_IN_USE);
    s->live++;
    s->high_water = maximum(s->high_water, s->live);
    return i;
}
int32_t fx_mem_pool_destroy(fx_mem_pool *s, uint32_t i) {
    if (i >= s->capacity || pool_link(s, i) != FX_MEM_IN_USE)
        return 0;
    poison(s->slots + (size_t)i * s->stride + s->value_offset, s->value_size, 0xD0);
    set_link(s, i, s->first_free);
    s->first_free = i;
    s->live--;
    return 1;
}
void *fx_mem_pool_at(const fx_mem_pool *s, uint32_t i) {
    return i < s->capacity ? s->slots + (size_t)i * s->stride + s->value_offset : NULL;
}
uint32_t fx_mem_pool_index_of(const fx_mem_pool *s, const void *p) {
    uintptr_t start = (uintptr_t)s->slots;
    uintptr_t address = (uintptr_t)p;
    if (address < start || address - start < s->value_offset)
        return FX_MEM_NONE;
    size_t offset = address - start - s->value_offset;
    if (offset % s->stride || offset / s->stride >= s->capacity)
        return FX_MEM_NONE;
    return (uint32_t)(offset / s->stride);
}
int32_t fx_mem_pool_is_live(const fx_mem_pool *s, uint32_t i) {
    return i < s->capacity && pool_link(s, i) == FX_MEM_IN_USE;
}
uint32_t fx_mem_pool_next(const fx_mem_pool *s, uint32_t *cursor) {
    if (!cursor)
        return FX_MEM_NONE;
    while (*cursor < s->capacity) {
        uint32_t i = (*cursor)++;
        if (fx_mem_pool_is_live(s, i))
            return i;
    }
    return FX_MEM_NONE;
}
void fx_mem_tracking_init(fx_mem_tracking *out, const fx_mem_allocator *child,
                         fx_mem_counters *counters, size_t n) {
    *out = (fx_mem_tracking){*child, counters, n};
    if (n)
        memset(counters, 0, n * sizeof(*counters));
}
static int budget(fx_mem_counters *c, size_t extra) {
    return extra <= SIZE_MAX - c->live_bytes &&
           (!c->limit || (c->live_bytes <= c->limit && extra <= c->limit - c->live_bytes));
}
static void account(fx_mem_counters *c, size_t old, size_t n) {
    if (n >= old) {
        size_t extra = n - old;
        c->live_bytes += extra;
        c->total_bytes += extra;
        c->peak_bytes = maximum(c->peak_bytes, c->live_bytes);
    } else
        c->live_bytes -= old - n;
}
void *fx_mem_tracking_alloc(fx_mem_tracking *s, size_t tag, size_t n, size_t a, uintptr_t ra) {
    if (tag >= s->count || !fx_mem_valid_alignment(a) || !s->child.alloc)
        return NULL;
    fx_mem_counters *c = &s->counters[tag];
    if (!budget(c, n)) {
        c->refused_count++;
        return NULL;
    }
    void *p = s->child.alloc(s->child.context, s->child.tag, n, a, ra);
    if (!p) {
        c->refused_count++;
        return NULL;
    }
    account(c, 0, n);
    c->live_count++;
    c->total_count++;
    return p;
}
int32_t fx_mem_tracking_resize(fx_mem_tracking *s, size_t tag, void *p, size_t old, size_t a,
                              size_t n, uintptr_t ra) {
    if (tag >= s->count || !s->child.resize)
        return 0;
    fx_mem_counters *c = &s->counters[tag];
    if (!c->live_count || c->live_bytes < old)
        return 0;
    if (n > old && !budget(c, n - old)) {
        c->refused_count++;
        return 0;
    }
    if (!s->child.resize(s->child.context, s->child.tag, p, old, a, n, ra))
        return 0;
    account(c, old, n);
    return 1;
}
void *fx_mem_tracking_remap(fx_mem_tracking *s, size_t tag, void *p, size_t old, size_t a, size_t n,
                           uintptr_t ra) {
    if (tag >= s->count || !s->child.remap)
        return NULL;
    fx_mem_counters *c = &s->counters[tag];
    if (!c->live_count || c->live_bytes < old)
        return NULL;
    if (n > old && !budget(c, n - old)) {
        c->refused_count++;
        return NULL;
    }
    void *next = s->child.remap(s->child.context, s->child.tag, p, old, a, n, ra);
    if (!next)
        return NULL;
    account(c, old, n);
    return next;
}
int32_t fx_mem_tracking_free(fx_mem_tracking *s, size_t tag, void *p, size_t n, size_t a,
                            uintptr_t ra) {
    if (tag >= s->count || !s->child.free)
        return 0;
    fx_mem_counters *c = &s->counters[tag];
    if (!c->live_count || n > c->live_bytes)
        return 0;
    c->live_count--;
    c->live_bytes -= n;
    s->child.free(s->child.context, s->child.tag, p, n, a, ra);
    return 1;
}
int32_t fx_mem_tracking_set_limit(fx_mem_tracking *s, size_t tag, size_t n) {
    if (tag >= s->count)
        return 0;
    s->counters[tag].limit = n;
    return 1;
}
void fx_mem_tracking_totals(fx_mem_counters *out, const fx_mem_tracking *s) {
    *out = (fx_mem_counters){0};
    for (size_t i = 0; i < s->count; i++) {
        const fx_mem_counters *c = &s->counters[i];
        out->live_bytes += c->live_bytes;
        out->live_count += c->live_count;
        out->peak_bytes += c->peak_bytes;
        out->total_bytes += c->total_bytes;
        out->total_count += c->total_count;
        out->refused_count += c->refused_count;
        out->limit += c->limit;
    }
}
size_t fx_mem_tracking_leak_count(const fx_mem_tracking *s) {
    size_t n = 0;
    for (size_t i = 0; i < s->count; i++)
        n += (s->counters[i].live_count != 0 || s->counters[i].live_bytes != 0);
    return n;
}
int32_t fx_mem_tracking_reset(fx_mem_tracking *s) {
    if (fx_mem_tracking_leak_count(s))
        return 0;
    for (size_t i = 0; i < s->count; i++) {
        size_t limit = s->counters[i].limit;
        s->counters[i] = (fx_mem_counters){0};
        s->counters[i].limit = limit;
    }
    return 1;
}
typedef struct text_writer {
    char *out;
    size_t cap, used;
} text_writer;
static void text(text_writer *w, const char *format, ...) {
    va_list args;
    va_start(args, format);
    size_t available = w->used < w->cap ? w->cap - w->used : 0;
    int n = vsnprintf(available ? w->out + w->used : NULL, available, format, args);
    va_end(args);
    if (n > 0)
        w->used += (size_t)n;
}
size_t fx_mem_tracking_report(char *out, size_t cap, const fx_mem_tracking *s,
                             const char *const *names) {
    text_writer w = {out, cap, 0};
    size_t width = 10;
    for (size_t i = 0; i < s->count; i++)
        if (names && names[i])
            width = maximum(width, strlen(names[i]) + 2);
    if (width > INT_MAX)
        return 0;
    text(&w, "%-*s%11s%12s%12s%9s%11s\n", (int)width, "category", "live", "peak", "total", "blocks",
         "limit");
    for (size_t i = 0; i < s->count; i++) {
        const fx_mem_counters *c = &s->counters[i];
        char name[32], live[64], peak[64], total[64], limit[64];
        snprintf(name, sizeof(name), "%zu", i);
        fx_mem_format_size(live, sizeof(live), c->live_bytes);
        fx_mem_format_size(peak, sizeof(peak), c->peak_bytes);
        fx_mem_format_size(total, sizeof(total), c->total_bytes);
        if (c->limit)
            fx_mem_format_size(limit, sizeof(limit), c->limit);
        else
            memcpy(limit, "-", 2);
        text(&w, "%-*s%11s%12s%12s%9zu%11s", (int)width, names && names[i] ? names[i] : name, live,
             peak, total, c->live_count, limit);
        if (c->refused_count)
            text(&w, "   %zu refused", c->refused_count);
        text(&w, "\n");
    }
    fx_mem_counters all;
    fx_mem_tracking_totals(&all, s);
    char live[64], total[64];
    fx_mem_format_size(live, sizeof(live), all.live_bytes);
    fx_mem_format_size(total, sizeof(total), all.total_bytes);
    text(&w, "%-*s%11s%12s%12s%9zu\n", (int)width, "total", live, "", total, all.live_count);
    if (all.live_count)
        text(&w, "\n%zu of %zu categories still hold something.\n", fx_mem_tracking_leak_count(s),
             s->count);
    return w.used;
}
static void *system_alloc(void *ctx, size_t tag, size_t n, size_t a, uintptr_t ra) {
    (void)ctx;
    (void)tag;
    (void)ra;
    size_t total;
    if (!fx_mem_valid_alignment(a))
        return NULL;
    a = maximum(a, _Alignof(void *));
    if (!add(n ? n : 1, a - 1, &total) || !add(total, sizeof(void *), &total))
        return NULL;
    void *base = malloc(total);
    if (!base)
        return NULL;
    size_t address;
    if (!fx_mem_forward(&address, (uintptr_t)base + sizeof(void *), a)) {
        free(base);
        return NULL;
    }
    memcpy((void *)(address - sizeof(void *)), &base, sizeof(base));
    return (void *)address;
}
static void system_free(void *ctx, size_t tag, void *p, size_t n, size_t a, uintptr_t ra) {
    (void)ctx;
    (void)tag;
    (void)n;
    (void)a;
    (void)ra;
    if (p) {
        void *base;
        memcpy(&base, (uint8_t *)p - sizeof(void *), sizeof(base));
        free(base);
    }
}
static int32_t system_resize(void *ctx, size_t tag, void *p, size_t old, size_t a, size_t n,
                             uintptr_t ra) {
    (void)ctx;
    (void)tag;
    (void)p;
    (void)a;
    (void)ra;
    return n <= old;
}
static void *system_remap(void *ctx, size_t tag, void *p, size_t old, size_t a, size_t n,
                          uintptr_t ra) {
    if (n <= old)
        return p;
    void *next = system_alloc(ctx, tag, n, a, ra);
    if (!next)
        return NULL;
    memcpy(next, p, old);
    system_free(ctx, tag, p, old, a, ra);
    return next;
}
struct fx_mem_resource {
    size_t refs;
    uint32_t kind;
    void *backing;
    size_t backing_size, backing_alignment;
    int borrowed;
    fx_mem_resource *parent;
    size_t parent_tag;
    union {
        fx_mem_arena arena;
        fx_mem_stack stack;
        fx_mem_free_list list;
        fx_mem_pool pool;
        fx_mem_tracking tracking;
    } state;
    fx_mem_node *finger; /* the free list's */
};
static void *resource_cb_alloc(void *ctx, size_t tag, size_t n, size_t a, uintptr_t ra) {
    (void)ra;
    return fx_mem_resource_alloc(ctx, tag, n, a);
}
static int32_t resource_cb_resize(void *ctx, size_t tag, void *p, size_t old, size_t a, size_t n,
                                  uintptr_t ra) {
    (void)ra;
    return fx_mem_resource_resize(ctx, tag, p, old, a, n);
}
static void *resource_cb_remap(void *ctx, size_t tag, void *p, size_t old, size_t a, size_t n,
                               uintptr_t ra) {
    (void)ra;
    return fx_mem_resource_remap(ctx, tag, p, old, a, n);
}
static void resource_cb_free(void *ctx, size_t tag, void *p, size_t n, size_t a, uintptr_t ra) {
    (void)ra;
    (void)fx_mem_resource_free(ctx, tag, p, n, a);
}
static fx_mem_allocator child_allocator(fx_mem_resource *parent, size_t tag) {
    return parent
               ? (fx_mem_allocator){parent,
                                   tag,
                                   resource_cb_alloc,
                                   resource_cb_resize,
                                   resource_cb_remap,
                                   resource_cb_free}
               : (fx_mem_allocator){NULL, 0, system_alloc, system_resize, system_remap, system_free};
}
static int valid_tag(const fx_mem_resource *s, size_t tag) {
    return s && (s->kind == FX_MEM_STACK      ? tag <= 1
                 : s->kind == FX_MEM_TRACKING ? tag < s->state.tracking.count
                                             : tag == 0 && s->kind != FX_MEM_POOL);
}
fx_mem_resource *fx_mem_resource_create(uint32_t kind, size_t capacity, size_t value_size,
                                      size_t alignment, fx_mem_resource *parent, size_t parent_tag) {
    if (kind > FX_MEM_TRACKING || (parent && !valid_tag(parent, parent_tag)))
        return NULL;
    fx_mem_resource *s = calloc(1, sizeof(*s));
    if (!s)
        return NULL;
    s->refs = 1;
    s->kind = kind;
    s->parent = parent;
    s->parent_tag = parent_tag;
    s->backing_alignment = maximum(GRAN, 16);
    fx_mem_allocator child = child_allocator(parent, parent_tag);
    size_t stride = 0, link = 0, bytes = capacity;
    if (kind == FX_MEM_POOL) {
        if (capacity > FX_MEM_IN_USE || !fx_mem_pool_layout(&stride, &link, value_size, alignment) ||
            !multiply(stride, capacity, &bytes))
            goto fail;
        s->backing_alignment = maximum(s->backing_alignment, alignment);
    }
    if (kind == FX_MEM_TRACKING) {
        if (!multiply(capacity, sizeof(fx_mem_counters), &bytes))
            goto fail; /* Counters are bookkeeping, not allocations charged to the tracked child. */
        s->backing = calloc(capacity ? capacity : 1, sizeof(fx_mem_counters));
    } else
        s->backing = child.alloc(child.context, child.tag, bytes, s->backing_alignment, 0);
    if (!s->backing)
        goto fail;
    s->backing_size = bytes;
    switch (kind) {
    case FX_MEM_ARENA:
        fx_mem_arena_init(&s->state.arena, s->backing, bytes);
        break;
    case FX_MEM_STACK:
        fx_mem_stack_init(&s->state.stack, s->backing, bytes);
        break;
    case FX_MEM_FREE_LIST:
        fx_mem_free_list_init_aligned(&s->state.list, s->backing, bytes);
        break;
    case FX_MEM_POOL:
        if (!fx_mem_pool_init(&s->state.pool, s->backing, capacity, stride, value_size, 0, link))
            goto fail_backing;
        break;
    case FX_MEM_TRACKING:
        fx_mem_tracking_init(&s->state.tracking, &child, s->backing, capacity);
        break;
    }
    if (parent)
        fx_mem_resource_retain(parent);
    return s;
fail_backing:
    child.free(child.context, child.tag, s->backing, bytes, s->backing_alignment, 0);
fail:
    free(s);
    return NULL;
}
fx_mem_resource *fx_mem_resource_borrow(uint32_t kind, void *buffer, size_t n) {
    if (kind > FX_MEM_FREE_LIST || (!buffer && n))
        return NULL;
    fx_mem_resource *s = calloc(1, sizeof(*s));
    if (!s)
        return NULL;
    s->refs = 1;
    s->kind = kind;
    s->borrowed = 1;
    s->backing = buffer;
    s->backing_size = n;
    if (kind == FX_MEM_ARENA)
        fx_mem_arena_init(&s->state.arena, buffer, n);
    else if (kind == FX_MEM_STACK)
        fx_mem_stack_init(&s->state.stack, buffer, n);
    else
        fx_mem_free_list_init(&s->state.list, buffer, n);
    return s;
}
void fx_mem_resource_retain(fx_mem_resource *s) {
    if (s)
        s->refs++;
}
void fx_mem_resource_release(fx_mem_resource *s) {
    if (!s || --s->refs)
        return;
    fx_mem_resource *parent = s->parent;
    if (!s->borrowed) {
        if (s->kind == FX_MEM_TRACKING)
            free(s->backing);
        else {
            fx_mem_allocator child = child_allocator(parent, s->parent_tag);
            child.free(child.context, child.tag, s->backing, s->backing_size, s->backing_alignment,
                       0);
        }
    }
    free(s);
    if (parent)
        fx_mem_resource_release(parent);
}
void *fx_mem_resource_alloc(fx_mem_resource *s, size_t tag, size_t n, size_t a) {
    if (!valid_tag(s, tag))
        return NULL;
    switch (s->kind) {
    case FX_MEM_ARENA:
        return fx_mem_arena_alloc(&s->state.arena, n, a);
    case FX_MEM_STACK:
        return fx_mem_stack_alloc(&s->state.stack, (uint32_t)tag, n, a);
    case FX_MEM_FREE_LIST:
        return fx_mem_free_list_alloc_near(&s->state.list, n, a, &s->finger);
    case FX_MEM_TRACKING:
        return fx_mem_tracking_alloc(&s->state.tracking, tag, n, a, 0);
    default:
        return NULL;
    }
}
int32_t fx_mem_resource_resize(fx_mem_resource *s, size_t tag, void *p, size_t old, size_t a,
                              size_t n) {
    if (!valid_tag(s, tag) || !fx_mem_is_aligned((uintptr_t)p, a))
        return 0;
    switch (s->kind) {
    case FX_MEM_ARENA:
        return fx_mem_arena_resize(&s->state.arena, p, old, n);
    case FX_MEM_STACK:
        return fx_mem_stack_resize(&s->state.stack, (uint32_t)tag, p, old, n);
    case FX_MEM_FREE_LIST:
        return fx_mem_free_list_resize_near(&s->state.list, p, old, n, &s->finger);
    case FX_MEM_TRACKING:
        return fx_mem_tracking_resize(&s->state.tracking, tag, p, old, a, n, 0);
    default:
        return 0;
    }
}
void *fx_mem_resource_remap(fx_mem_resource *s, size_t tag, void *p, size_t old, size_t a, size_t n) {
    if (!valid_tag(s, tag) || !fx_mem_is_aligned((uintptr_t)p, a))
        return NULL;
    if (s->kind == FX_MEM_TRACKING)
        return fx_mem_tracking_remap(&s->state.tracking, tag, p, old, a, n, 0);
    return fx_mem_resource_resize(s, tag, p, old, a, n) ? p : NULL;
}
int32_t fx_mem_resource_free(fx_mem_resource *s, size_t tag, void *p, size_t n, size_t a) {
    if (!valid_tag(s, tag) || !fx_mem_is_aligned((uintptr_t)p, a))
        return 0;
    switch (s->kind) {
    case FX_MEM_ARENA:
        return fx_mem_arena_free(&s->state.arena, p, n);
    case FX_MEM_STACK:
        return fx_mem_stack_free(&s->state.stack, (uint32_t)tag, p, n);
    case FX_MEM_FREE_LIST:
        return fx_mem_free_list_free_near(&s->state.list, p, n, &s->finger);
    case FX_MEM_TRACKING:
        return fx_mem_tracking_free(&s->state.tracking, tag, p, n, a, 0);
    default:
        return 0;
    }
}
void fx_mem_resource_info(fx_mem_info *out, const fx_mem_resource *s) {
    *out = (fx_mem_info){0};
    if (!s)
        return;
    out->bytes = s->backing_size;
    switch (s->kind) {
    case FX_MEM_ARENA: {
        const fx_mem_arena *p = &s->state.arena;
        out->capacity = p->capacity;
        out->used = p->used;
        out->high_water = p->high_water;
        out->remaining = p->capacity - p->used;
        break;
    }
    case FX_MEM_STACK: {
        const fx_mem_stack *p = &s->state.stack;
        out->capacity = p->capacity;
        out->front_used = p->front_used;
        out->back_used = p->back_used;
        out->front_high_water = p->front_high_water;
        out->back_high_water = p->back_high_water;
        out->used = p->front_used + p->back_used;
        out->high_water = maximum(p->front_high_water, p->back_high_water);
        out->remaining = p->capacity - out->used;
        break;
    }
    case FX_MEM_FREE_LIST: {
        const fx_mem_free_list *p = &s->state.list;
        out->capacity = fx_mem_free_list_capacity(p);
        out->used = p->used;
        out->high_water = p->high_water;
        out->remaining = fx_mem_free_list_free_bytes(p);
        out->largest_free = fx_mem_free_list_largest(p);
        out->block_count = fx_mem_free_list_blocks(p);
        break;
    }
    case FX_MEM_POOL: {
        const fx_mem_pool *p = &s->state.pool;
        out->capacity = p->capacity;
        out->live = p->live;
        out->used = p->live * p->stride;
        out->high_water = p->high_water;
        out->remaining = p->capacity - p->live;
        break;
    }
    case FX_MEM_TRACKING: {
        fx_mem_counters all;
        fx_mem_tracking_totals(&all, &s->state.tracking);
        out->used = all.live_bytes;
        out->live = all.live_count;
        out->high_water = all.peak_bytes;
        break;
    }
    }
}
int32_t fx_mem_resource_reset(fx_mem_resource *s, size_t tag) {
    if (!s)
        return 0;
    switch (s->kind) {
    case FX_MEM_ARENA:
        if (tag)
            return 0;
        fx_mem_arena_reset(&s->state.arena);
        return 1;
    case FX_MEM_STACK:
        if (tag > 1)
            return 0;
        fx_mem_stack_reset(&s->state.stack, (uint32_t)tag);
        return 1;
    case FX_MEM_FREE_LIST:
        if (tag)
            return 0;
        fx_mem_free_list_reset(&s->state.list);
        s->finger = NULL;
        return 1;
    case FX_MEM_POOL:
        if (tag)
            return 0;
        fx_mem_pool_reset(&s->state.pool);
        return 1;
    case FX_MEM_TRACKING:
        return tag == 0 && fx_mem_tracking_reset(&s->state.tracking);
    default:
        return 0;
    }
}
size_t fx_mem_resource_mark(const fx_mem_resource *s, size_t tag) {
    if (!s)
        return 0;
    if (s->kind == FX_MEM_ARENA)
        return s->state.arena.used;
    if (s->kind == FX_MEM_STACK && tag <= 1)
        return tag ? s->state.stack.back_used : s->state.stack.front_used;
    return 0;
}
int32_t fx_mem_resource_restore(fx_mem_resource *s, size_t tag, size_t mark) {
    if (!s)
        return 0;
    if (s->kind == FX_MEM_ARENA && tag == 0) {
        fx_mem_arena_restore(&s->state.arena, mark);
        return 1;
    }
    if (s->kind == FX_MEM_STACK && tag <= 1) {
        fx_mem_stack_restore(&s->state.stack, (uint32_t)tag, mark);
        return 1;
    }
    return 0;
}
int32_t fx_mem_resource_owns(const fx_mem_resource *s, const void *p, size_t n) {
    if (!s)
        return 0;
    if (s->kind == FX_MEM_FREE_LIST)
        return fx_mem_owns_slice(s->state.list.buffer, s->state.list.capacity, p, n);
    return s->kind != FX_MEM_TRACKING && fx_mem_owns_slice(s->backing, s->backing_size, p, n);
}
int32_t fx_mem_resource_is_last(const fx_mem_resource *s, const void *p, size_t n) {
    return s && s->kind == FX_MEM_ARENA && fx_mem_arena_is_last(&s->state.arena, p, n);
}
int32_t fx_mem_resource_side_of(const fx_mem_resource *s, const void *p, size_t n) {
    return s && s->kind == FX_MEM_STACK ? fx_mem_stack_side_of(&s->state.stack, p, n) : -1;
}
uint32_t fx_mem_resource_pool_create(fx_mem_resource *s) {
    return s && s->kind == FX_MEM_POOL ? fx_mem_pool_create(&s->state.pool) : FX_MEM_NONE;
}
int32_t fx_mem_resource_pool_destroy(fx_mem_resource *s, uint32_t i) {
    return s && s->kind == FX_MEM_POOL && fx_mem_pool_destroy(&s->state.pool, i);
}
void *fx_mem_resource_pool_at(const fx_mem_resource *s, uint32_t i) {
    return s && s->kind == FX_MEM_POOL ? fx_mem_pool_at(&s->state.pool, i) : NULL;
}
uint32_t fx_mem_resource_pool_index_of(const fx_mem_resource *s, const void *p) {
    return s && s->kind == FX_MEM_POOL ? fx_mem_pool_index_of(&s->state.pool, p) : FX_MEM_NONE;
}
int32_t fx_mem_resource_pool_is_live(const fx_mem_resource *s, uint32_t i) {
    return s && s->kind == FX_MEM_POOL && fx_mem_pool_is_live(&s->state.pool, i);
}
uint32_t fx_mem_resource_pool_next(const fx_mem_resource *s, uint32_t *cursor) {
    return s && s->kind == FX_MEM_POOL ? fx_mem_pool_next(&s->state.pool, cursor) : FX_MEM_NONE;
}
int32_t fx_mem_resource_set_limit(fx_mem_resource *s, size_t tag, size_t n) {
    return s && s->kind == FX_MEM_TRACKING && fx_mem_tracking_set_limit(&s->state.tracking, tag, n);
}
int32_t fx_mem_resource_stats(fx_mem_counters *out, const fx_mem_resource *s, size_t tag) {
    if (!out || !s || s->kind != FX_MEM_TRACKING || tag >= s->state.tracking.count)
        return 0;
    *out = s->state.tracking.counters[tag];
    return 1;
}
void fx_mem_resource_totals(fx_mem_counters *out, const fx_mem_resource *s) {
    if (s && s->kind == FX_MEM_TRACKING)
        fx_mem_tracking_totals(out, &s->state.tracking);
    else
        *out = (fx_mem_counters){0};
}
size_t fx_mem_resource_leak_count(const fx_mem_resource *s) {
    return s && s->kind == FX_MEM_TRACKING ? fx_mem_tracking_leak_count(&s->state.tracking) : 0;
}
size_t fx_mem_resource_report(char *out, size_t cap, const fx_mem_resource *s,
                             const char *const *names) {
    if (s && s->kind == FX_MEM_TRACKING)
        return fx_mem_tracking_report(out, cap, &s->state.tracking, names);
    if (cap && out)
        *out = 0;
    return 0;
}

fx_mem_resource *fx_mem_resource_pool_borrow(void *slots, size_t count, size_t stride, size_t size,
                                           size_t value_off, size_t link_off) {
    fx_mem_resource *s = calloc(1, sizeof(*s));
    if (!s)
        return NULL;
    if (!fx_mem_pool_init(&s->state.pool, slots, count, stride, size, value_off, link_off)) {
        free(s);
        return NULL;
    }
    s->refs = 1;
    s->kind = FX_MEM_POOL;
    s->borrowed = 1;
    s->backing = slots;
    s->backing_size = count * stride;
    return s;
}
int32_t fx_mem_resource_verify(const fx_mem_resource *s) {
    return s && s->kind == FX_MEM_FREE_LIST && fx_mem_free_list_verify(&s->state.list);
}
