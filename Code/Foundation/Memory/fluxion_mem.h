// SPDX-License-Identifier: MIT OR Apache-2.0
#ifndef FLUXION_MEM_H
#define FLUXION_MEM_H
#include <stddef.h>
#include <stdint.h>
#include "fluxion_basics.h"

#if !defined(FX_MEM_SHARED)
# define FX_MEM_API
#elif defined(FX_MEM_BUILD)
# define FX_MEM_API FX_EXPORT
#else
# define FX_MEM_API FX_IMPORT
#endif
#ifdef __cplusplus
extern "C" {
#endif
#define FX_MEM_ABI_VERSION 1u
#define FX_MEM_NONE UINT32_MAX
#define FX_MEM_IN_USE (UINT32_MAX - 1u)
enum fx_mem_kind { FX_MEM_ARENA, FX_MEM_STACK, FX_MEM_FREE_LIST, FX_MEM_POOL, FX_MEM_TRACKING };
enum fx_mem_side { FX_MEM_FRONT, FX_MEM_BACK };
/* Alignments are nonzero powers of two, in bytes. Allocators are single-threaded.
   A buffer, state, callback context, or allocation must outlive its users.
   Free/resize require the original pointer, length and alignment; pool indices must
   refer to the current pool generation. Reset/restore invalidate reclaimed blocks.
   Failed allocations and resizes leave the original allocation intact. */
typedef struct fx_mem_arena {
    uint8_t *buffer;
    size_t capacity, used, high_water;
} fx_mem_arena;
typedef struct fx_mem_stack {
    uint8_t *buffer;
    size_t capacity, front_used, back_used, front_high_water, back_high_water;
} fx_mem_stack;
typedef struct fx_mem_node {
    size_t size;
    struct fx_mem_node *next;
} fx_mem_node;
typedef struct fx_mem_free_list {
    uint8_t *buffer;
    size_t capacity;
    fx_mem_node *first;
    size_t used, high_water;
} fx_mem_free_list;
typedef struct fx_mem_pool {
    uint8_t *slots;
    size_t capacity, stride, value_size, value_offset, link_offset;
    uint32_t first_free;
    size_t live, high_water;
} fx_mem_pool;
typedef struct fx_mem_counters {
    size_t live_bytes, live_count, peak_bytes, total_bytes, total_count, refused_count, limit;
} fx_mem_counters;
typedef void *(*fx_mem_alloc_fn)(void *, size_t, size_t, size_t, uintptr_t);
typedef int32_t (*fx_mem_resize_fn)(void *, size_t, void *, size_t, size_t, size_t, uintptr_t);
typedef void *(*fx_mem_remap_fn)(void *, size_t, void *, size_t, size_t, size_t, uintptr_t);
typedef void (*fx_mem_free_fn)(void *, size_t, void *, size_t, size_t, uintptr_t);
typedef struct fx_mem_allocator {
    void *context;
    size_t tag;
    fx_mem_alloc_fn alloc;
    fx_mem_resize_fn resize;
    fx_mem_remap_fn remap;
    fx_mem_free_fn free;
} fx_mem_allocator;
typedef struct fx_mem_tracking {
    fx_mem_allocator child;
    fx_mem_counters *counters;
    size_t count;
} fx_mem_tracking;
FX_MEM_API uint32_t fx_mem_abi_version(void);
FX_MEM_API int32_t fx_mem_poison_enabled(void);
FX_MEM_API int32_t fx_mem_valid_alignment(size_t alignment);
FX_MEM_API int32_t fx_mem_forward(size_t *out, size_t value, size_t alignment);
FX_MEM_API size_t fx_mem_backward(size_t value, size_t alignment);
FX_MEM_API int32_t fx_mem_is_aligned(size_t value, size_t alignment);
FX_MEM_API int32_t fx_mem_padding(size_t *out, size_t value, size_t alignment);
FX_MEM_API size_t fx_mem_stricter(size_t a, size_t b);
FX_MEM_API int32_t fx_mem_owns(const void *region, size_t length, const void *pointer);
FX_MEM_API int32_t fx_mem_owns_slice(const void *region, size_t length, const void *pointer,
                                   size_t size);
/* Text functions return the required UTF-8 length (excluding NUL); output may be NULL
   with capacity zero. A nonempty destination is always NUL-terminated. */
FX_MEM_API size_t fx_mem_format_size(char *out, size_t capacity, size_t bytes);
FX_MEM_API void fx_mem_arena_init(fx_mem_arena *out, void *buffer, size_t capacity);
FX_MEM_API void *fx_mem_arena_alloc(fx_mem_arena *self, size_t size, size_t alignment);
FX_MEM_API int32_t fx_mem_arena_resize(fx_mem_arena *self, void *pointer, size_t old_size,
                                     size_t new_size);
FX_MEM_API int32_t fx_mem_arena_free(fx_mem_arena *self, void *pointer, size_t size);
FX_MEM_API void fx_mem_arena_reset(fx_mem_arena *self);
FX_MEM_API void fx_mem_arena_restore(fx_mem_arena *self, size_t mark);
FX_MEM_API int32_t fx_mem_arena_is_last(const fx_mem_arena *self, const void *pointer, size_t size);
FX_MEM_API void fx_mem_stack_init(fx_mem_stack *out, void *buffer, size_t capacity);
FX_MEM_API void *fx_mem_stack_alloc(fx_mem_stack *self, uint32_t side, size_t size, size_t alignment);
FX_MEM_API int32_t fx_mem_stack_resize(fx_mem_stack *self, uint32_t side, void *pointer,
                                     size_t old_size, size_t new_size);
FX_MEM_API int32_t fx_mem_stack_free(fx_mem_stack *self, uint32_t side, void *pointer, size_t size);
FX_MEM_API void fx_mem_stack_reset(fx_mem_stack *self, uint32_t side);
FX_MEM_API void fx_mem_stack_restore(fx_mem_stack *self, uint32_t side, size_t mark);
FX_MEM_API int32_t fx_mem_stack_side_of(const fx_mem_stack *self, const void *pointer, size_t size);
FX_MEM_API void fx_mem_free_list_init(fx_mem_free_list *out, void *buffer, size_t capacity);
/* Preserves the exact backing length, for freeing an aligned parent allocation. */
FX_MEM_API void fx_mem_free_list_init_aligned(fx_mem_free_list *out, void *buffer, size_t capacity);
FX_MEM_API void *fx_mem_free_list_alloc(fx_mem_free_list *self, size_t size, size_t alignment);
FX_MEM_API int32_t fx_mem_free_list_resize(fx_mem_free_list *self, void *pointer, size_t old_size,
                                         size_t new_size);
FX_MEM_API int32_t fx_mem_free_list_free(fx_mem_free_list *self, void *pointer, size_t size);
FX_MEM_API void fx_mem_free_list_reset(fx_mem_free_list *self);
FX_MEM_API size_t fx_mem_free_list_capacity(const fx_mem_free_list *self);
FX_MEM_API size_t fx_mem_free_list_free_bytes(const fx_mem_free_list *self);
FX_MEM_API size_t fx_mem_free_list_largest(const fx_mem_free_list *self);
FX_MEM_API size_t fx_mem_free_list_blocks(const fx_mem_free_list *self);
FX_MEM_API int32_t fx_mem_free_list_verify(const fx_mem_free_list *self);
/* alloc, resize and free that start their walk of the free blocks from *finger,
   the block the last of them touched, rather than the first: the same results,
   found sooner when calls land near each other. *finger starts NULL; once one
   of these has used it, every change to the list goes through them with it,
   or it is set back to NULL (after a reset, or a call without it). */
FX_MEM_API void *fx_mem_free_list_alloc_near(fx_mem_free_list *self, size_t size, size_t alignment,
                                           fx_mem_node **finger);
FX_MEM_API int32_t fx_mem_free_list_resize_near(fx_mem_free_list *self, void *pointer,
                                              size_t old_size, size_t new_size,
                                              fx_mem_node **finger);
FX_MEM_API int32_t fx_mem_free_list_free_near(fx_mem_free_list *self, void *pointer, size_t size,
                                            fx_mem_node **finger);
FX_MEM_API int32_t fx_mem_pool_layout(size_t *stride, size_t *link_offset, size_t value_size,
                                    size_t alignment);
FX_MEM_API int32_t fx_mem_pool_init(fx_mem_pool *out, void *slots, size_t count, size_t stride,
                                  size_t value_size, size_t value_offset, size_t link_offset);
FX_MEM_API void fx_mem_pool_reset(fx_mem_pool *self);
FX_MEM_API uint32_t fx_mem_pool_create(fx_mem_pool *self);
FX_MEM_API int32_t fx_mem_pool_destroy(fx_mem_pool *self, uint32_t index);
FX_MEM_API void *fx_mem_pool_at(const fx_mem_pool *self, uint32_t index);
FX_MEM_API uint32_t fx_mem_pool_index_of(const fx_mem_pool *self, const void *pointer);
FX_MEM_API int32_t fx_mem_pool_is_live(const fx_mem_pool *self, uint32_t index);
FX_MEM_API uint32_t fx_mem_pool_next(const fx_mem_pool *self, uint32_t *cursor);
FX_MEM_API void fx_mem_tracking_init(fx_mem_tracking *out, const fx_mem_allocator *child,
                                   fx_mem_counters *counters, size_t count);
FX_MEM_API void *fx_mem_tracking_alloc(fx_mem_tracking *self, size_t category, size_t size,
                                     size_t alignment, uintptr_t return_address);
FX_MEM_API int32_t fx_mem_tracking_resize(fx_mem_tracking *self, size_t category, void *pointer,
                                        size_t old_size, size_t alignment, size_t new_size,
                                        uintptr_t return_address);
FX_MEM_API void *fx_mem_tracking_remap(fx_mem_tracking *self, size_t category, void *pointer,
                                     size_t old_size, size_t alignment, size_t new_size,
                                     uintptr_t return_address);
FX_MEM_API int32_t fx_mem_tracking_free(fx_mem_tracking *self, size_t category, void *pointer,
                                      size_t size, size_t alignment, uintptr_t return_address);
FX_MEM_API int32_t fx_mem_tracking_set_limit(fx_mem_tracking *self, size_t category, size_t limit);
FX_MEM_API void fx_mem_tracking_totals(fx_mem_counters *out, const fx_mem_tracking *self);
FX_MEM_API size_t fx_mem_tracking_leak_count(const fx_mem_tracking *self);
FX_MEM_API int32_t fx_mem_tracking_reset(fx_mem_tracking *self);
FX_MEM_API size_t fx_mem_tracking_report(char *out, size_t capacity, const fx_mem_tracking *self,
                                       const char *const *names);
/* Owned resources retain their native parent. Borrowed buffers stay caller-owned.
   Retain/release are not synchronization; sharing across threads requires a lock. */
typedef struct fx_mem_resource fx_mem_resource;
typedef struct fx_mem_info {
    size_t capacity, used, high_water, remaining, front_used, back_used, front_high_water,
        back_high_water, live, largest_free, block_count, bytes;
} fx_mem_info;
FX_MEM_API fx_mem_resource *fx_mem_resource_create(uint32_t kind, size_t capacity, size_t value_size,
                                                size_t alignment, fx_mem_resource *parent,
                                                size_t parent_tag);
FX_MEM_API fx_mem_resource *fx_mem_resource_borrow(uint32_t kind, void *buffer, size_t capacity);
FX_MEM_API fx_mem_resource *fx_mem_resource_pool_borrow(void *slots, size_t count, size_t stride,
                                                     size_t value_size, size_t value_offset,
                                                     size_t link_offset);
FX_MEM_API int32_t fx_mem_resource_verify(const fx_mem_resource *self);
FX_MEM_API void fx_mem_resource_retain(fx_mem_resource *self);
FX_MEM_API void fx_mem_resource_release(fx_mem_resource *self);
FX_MEM_API void *fx_mem_resource_alloc(fx_mem_resource *self, size_t tag, size_t size,
                                     size_t alignment);
FX_MEM_API int32_t fx_mem_resource_resize(fx_mem_resource *self, size_t tag, void *pointer,
                                        size_t old_size, size_t alignment, size_t new_size);
FX_MEM_API void *fx_mem_resource_remap(fx_mem_resource *self, size_t tag, void *pointer,
                                     size_t old_size, size_t alignment, size_t new_size);
FX_MEM_API int32_t fx_mem_resource_free(fx_mem_resource *self, size_t tag, void *pointer, size_t size,
                                      size_t alignment);
FX_MEM_API void fx_mem_resource_info(fx_mem_info *out, const fx_mem_resource *self);
FX_MEM_API int32_t fx_mem_resource_reset(fx_mem_resource *self, size_t tag);
FX_MEM_API size_t fx_mem_resource_mark(const fx_mem_resource *self, size_t tag);
FX_MEM_API int32_t fx_mem_resource_restore(fx_mem_resource *self, size_t tag, size_t mark);
FX_MEM_API int32_t fx_mem_resource_owns(const fx_mem_resource *self, const void *pointer, size_t size);
FX_MEM_API int32_t fx_mem_resource_is_last(const fx_mem_resource *self, const void *pointer,
                                         size_t size);
FX_MEM_API int32_t fx_mem_resource_side_of(const fx_mem_resource *self, const void *pointer,
                                         size_t size);
FX_MEM_API uint32_t fx_mem_resource_pool_create(fx_mem_resource *self);
FX_MEM_API int32_t fx_mem_resource_pool_destroy(fx_mem_resource *self, uint32_t index);
FX_MEM_API void *fx_mem_resource_pool_at(const fx_mem_resource *self, uint32_t index);
FX_MEM_API uint32_t fx_mem_resource_pool_index_of(const fx_mem_resource *self, const void *pointer);
FX_MEM_API int32_t fx_mem_resource_pool_is_live(const fx_mem_resource *self, uint32_t index);
FX_MEM_API uint32_t fx_mem_resource_pool_next(const fx_mem_resource *self, uint32_t *cursor);
FX_MEM_API int32_t fx_mem_resource_set_limit(fx_mem_resource *self, size_t category, size_t limit);
FX_MEM_API int32_t fx_mem_resource_stats(fx_mem_counters *out, const fx_mem_resource *self,
                                       size_t category);
FX_MEM_API void fx_mem_resource_totals(fx_mem_counters *out, const fx_mem_resource *self);
FX_MEM_API size_t fx_mem_resource_leak_count(const fx_mem_resource *self);
FX_MEM_API size_t fx_mem_resource_report(char *out, size_t capacity, const fx_mem_resource *self,
                                       const char *const *names);
#ifdef __cplusplus
}
#endif
#endif
