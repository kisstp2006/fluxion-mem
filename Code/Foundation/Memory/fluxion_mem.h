// SPDX-License-Identifier: BSL-1.0
#ifndef FLUXION_MEM_H
#define FLUXION_MEM_H
#include <stddef.h>
#include <stdint.h>
#if defined(_WIN32) && defined(FX_MEM_SHARED)
#if defined(FX_MEM_BUILD)
#define FX_MEM_API __declspec(dllexport)
#else
#define FX_MEM_API __declspec(dllimport)
#endif
#elif defined(FX_MEM_SHARED) && defined(FX_MEM_BUILD) && defined(__GNUC__)
#define FX_MEM_API __attribute__((visibility("default")))
#else
#define FX_MEM_API
#endif
#ifdef __cplusplus
extern "C" {
#endif
#define FXMEM_ABI_VERSION 1u
#define FXMEM_NONE UINT32_MAX
#define FXMEM_IN_USE (UINT32_MAX - 1u)
enum fxmem_kind { FXMEM_ARENA, FXMEM_STACK, FXMEM_FREE_LIST, FXMEM_POOL, FXMEM_TRACKING };
enum fxmem_side { FXMEM_FRONT, FXMEM_BACK };
/* Alignments are nonzero powers of two, in bytes. Allocators are single-threaded.
   A buffer, state, callback context, or allocation must outlive its users.
   Free/resize require the original pointer, length and alignment; pool indices must
   refer to the current pool generation. Reset/restore invalidate reclaimed blocks.
   Failed allocations and resizes leave the original allocation intact. */
typedef struct fxmem_arena {
    uint8_t *buffer;
    size_t capacity, used, high_water;
} fxmem_arena;
typedef struct fxmem_stack {
    uint8_t *buffer;
    size_t capacity, front_used, back_used, front_high_water, back_high_water;
} fxmem_stack;
typedef struct fxmem_node {
    size_t size;
    struct fxmem_node *next;
} fxmem_node;
typedef struct fxmem_free_list {
    uint8_t *buffer;
    size_t capacity;
    fxmem_node *first;
    size_t used, high_water;
} fxmem_free_list;
typedef struct fxmem_pool {
    uint8_t *slots;
    size_t capacity, stride, value_size, value_offset, link_offset;
    uint32_t first_free;
    size_t live, high_water;
} fxmem_pool;
typedef struct fxmem_counters {
    size_t live_bytes, live_count, peak_bytes, total_bytes, total_count, refused_count, limit;
} fxmem_counters;
typedef void *(*fxmem_alloc_fn)(void *, size_t, size_t, size_t, uintptr_t);
typedef int32_t (*fxmem_resize_fn)(void *, size_t, void *, size_t, size_t, size_t, uintptr_t);
typedef void *(*fxmem_remap_fn)(void *, size_t, void *, size_t, size_t, size_t, uintptr_t);
typedef void (*fxmem_free_fn)(void *, size_t, void *, size_t, size_t, uintptr_t);
typedef struct fxmem_allocator {
    void *context;
    size_t tag;
    fxmem_alloc_fn alloc;
    fxmem_resize_fn resize;
    fxmem_remap_fn remap;
    fxmem_free_fn free;
} fxmem_allocator;
typedef struct fxmem_tracking {
    fxmem_allocator child;
    fxmem_counters *counters;
    size_t count;
} fxmem_tracking;
FX_MEM_API uint32_t fxmem_abi_version(void);
FX_MEM_API int32_t fxmem_poison_enabled(void);
FX_MEM_API int32_t fxmem_valid_alignment(size_t alignment);
FX_MEM_API int32_t fxmem_forward(size_t *out, size_t value, size_t alignment);
FX_MEM_API size_t fxmem_backward(size_t value, size_t alignment);
FX_MEM_API int32_t fxmem_is_aligned(size_t value, size_t alignment);
FX_MEM_API int32_t fxmem_padding(size_t *out, size_t value, size_t alignment);
FX_MEM_API size_t fxmem_stricter(size_t a, size_t b);
FX_MEM_API int32_t fxmem_owns(const void *region, size_t length, const void *pointer);
FX_MEM_API int32_t fxmem_owns_slice(const void *region, size_t length, const void *pointer,
                                   size_t size);
/* Text functions return the required UTF-8 length (excluding NUL); output may be NULL
   with capacity zero. A nonempty destination is always NUL-terminated. */
FX_MEM_API size_t fxmem_format_size(char *out, size_t capacity, size_t bytes);
FX_MEM_API void fxmem_arena_init(fxmem_arena *out, void *buffer, size_t capacity);
FX_MEM_API void *fxmem_arena_alloc(fxmem_arena *self, size_t size, size_t alignment);
FX_MEM_API int32_t fxmem_arena_resize(fxmem_arena *self, void *pointer, size_t old_size,
                                     size_t new_size);
FX_MEM_API int32_t fxmem_arena_free(fxmem_arena *self, void *pointer, size_t size);
FX_MEM_API void fxmem_arena_reset(fxmem_arena *self);
FX_MEM_API void fxmem_arena_restore(fxmem_arena *self, size_t mark);
FX_MEM_API int32_t fxmem_arena_is_last(const fxmem_arena *self, const void *pointer, size_t size);
FX_MEM_API void fxmem_stack_init(fxmem_stack *out, void *buffer, size_t capacity);
FX_MEM_API void *fxmem_stack_alloc(fxmem_stack *self, uint32_t side, size_t size, size_t alignment);
FX_MEM_API int32_t fxmem_stack_resize(fxmem_stack *self, uint32_t side, void *pointer,
                                     size_t old_size, size_t new_size);
FX_MEM_API int32_t fxmem_stack_free(fxmem_stack *self, uint32_t side, void *pointer, size_t size);
FX_MEM_API void fxmem_stack_reset(fxmem_stack *self, uint32_t side);
FX_MEM_API void fxmem_stack_restore(fxmem_stack *self, uint32_t side, size_t mark);
FX_MEM_API int32_t fxmem_stack_side_of(const fxmem_stack *self, const void *pointer, size_t size);
FX_MEM_API void fxmem_free_list_init(fxmem_free_list *out, void *buffer, size_t capacity);
/* Preserves the exact backing length, for freeing an aligned parent allocation. */
FX_MEM_API void fxmem_free_list_init_aligned(fxmem_free_list *out, void *buffer, size_t capacity);
FX_MEM_API void *fxmem_free_list_alloc(fxmem_free_list *self, size_t size, size_t alignment);
FX_MEM_API int32_t fxmem_free_list_resize(fxmem_free_list *self, void *pointer, size_t old_size,
                                         size_t new_size);
FX_MEM_API int32_t fxmem_free_list_free(fxmem_free_list *self, void *pointer, size_t size);
FX_MEM_API void fxmem_free_list_reset(fxmem_free_list *self);
FX_MEM_API size_t fxmem_free_list_capacity(const fxmem_free_list *self);
FX_MEM_API size_t fxmem_free_list_free_bytes(const fxmem_free_list *self);
FX_MEM_API size_t fxmem_free_list_largest(const fxmem_free_list *self);
FX_MEM_API size_t fxmem_free_list_blocks(const fxmem_free_list *self);
FX_MEM_API int32_t fxmem_free_list_verify(const fxmem_free_list *self);
/* alloc, resize and free that start their walk of the free blocks from *finger,
   the block the last of them touched, rather than the first: the same results,
   found sooner when calls land near each other. *finger starts NULL; once one
   of these has used it, every change to the list goes through them with it,
   or it is set back to NULL (after a reset, or a call without it). */
FX_MEM_API void *fxmem_free_list_alloc_near(fxmem_free_list *self, size_t size, size_t alignment,
                                           fxmem_node **finger);
FX_MEM_API int32_t fxmem_free_list_resize_near(fxmem_free_list *self, void *pointer,
                                              size_t old_size, size_t new_size,
                                              fxmem_node **finger);
FX_MEM_API int32_t fxmem_free_list_free_near(fxmem_free_list *self, void *pointer, size_t size,
                                            fxmem_node **finger);
FX_MEM_API int32_t fxmem_pool_layout(size_t *stride, size_t *link_offset, size_t value_size,
                                    size_t alignment);
FX_MEM_API int32_t fxmem_pool_init(fxmem_pool *out, void *slots, size_t count, size_t stride,
                                  size_t value_size, size_t value_offset, size_t link_offset);
FX_MEM_API void fxmem_pool_reset(fxmem_pool *self);
FX_MEM_API uint32_t fxmem_pool_create(fxmem_pool *self);
FX_MEM_API int32_t fxmem_pool_destroy(fxmem_pool *self, uint32_t index);
FX_MEM_API void *fxmem_pool_at(const fxmem_pool *self, uint32_t index);
FX_MEM_API uint32_t fxmem_pool_index_of(const fxmem_pool *self, const void *pointer);
FX_MEM_API int32_t fxmem_pool_is_live(const fxmem_pool *self, uint32_t index);
FX_MEM_API uint32_t fxmem_pool_next(const fxmem_pool *self, uint32_t *cursor);
FX_MEM_API void fxmem_tracking_init(fxmem_tracking *out, const fxmem_allocator *child,
                                   fxmem_counters *counters, size_t count);
FX_MEM_API void *fxmem_tracking_alloc(fxmem_tracking *self, size_t category, size_t size,
                                     size_t alignment, uintptr_t return_address);
FX_MEM_API int32_t fxmem_tracking_resize(fxmem_tracking *self, size_t category, void *pointer,
                                        size_t old_size, size_t alignment, size_t new_size,
                                        uintptr_t return_address);
FX_MEM_API void *fxmem_tracking_remap(fxmem_tracking *self, size_t category, void *pointer,
                                     size_t old_size, size_t alignment, size_t new_size,
                                     uintptr_t return_address);
FX_MEM_API int32_t fxmem_tracking_free(fxmem_tracking *self, size_t category, void *pointer,
                                      size_t size, size_t alignment, uintptr_t return_address);
FX_MEM_API int32_t fxmem_tracking_set_limit(fxmem_tracking *self, size_t category, size_t limit);
FX_MEM_API void fxmem_tracking_totals(fxmem_counters *out, const fxmem_tracking *self);
FX_MEM_API size_t fxmem_tracking_leak_count(const fxmem_tracking *self);
FX_MEM_API int32_t fxmem_tracking_reset(fxmem_tracking *self);
FX_MEM_API size_t fxmem_tracking_report(char *out, size_t capacity, const fxmem_tracking *self,
                                       const char *const *names);
/* Owned resources retain their native parent. Borrowed buffers stay caller-owned.
   Retain/release are not synchronization; sharing across threads requires a lock. */
typedef struct fxmem_resource fxmem_resource;
typedef struct fxmem_info {
    size_t capacity, used, high_water, remaining, front_used, back_used, front_high_water,
        back_high_water, live, largest_free, block_count, bytes;
} fxmem_info;
FX_MEM_API fxmem_resource *fxmem_resource_create(uint32_t kind, size_t capacity, size_t value_size,
                                                size_t alignment, fxmem_resource *parent,
                                                size_t parent_tag);
FX_MEM_API fxmem_resource *fxmem_resource_borrow(uint32_t kind, void *buffer, size_t capacity);
FX_MEM_API fxmem_resource *fxmem_resource_pool_borrow(void *slots, size_t count, size_t stride,
                                                     size_t value_size, size_t value_offset,
                                                     size_t link_offset);
FX_MEM_API int32_t fxmem_resource_verify(const fxmem_resource *self);
FX_MEM_API void fxmem_resource_retain(fxmem_resource *self);
FX_MEM_API void fxmem_resource_release(fxmem_resource *self);
FX_MEM_API void *fxmem_resource_alloc(fxmem_resource *self, size_t tag, size_t size,
                                     size_t alignment);
FX_MEM_API int32_t fxmem_resource_resize(fxmem_resource *self, size_t tag, void *pointer,
                                        size_t old_size, size_t alignment, size_t new_size);
FX_MEM_API void *fxmem_resource_remap(fxmem_resource *self, size_t tag, void *pointer,
                                     size_t old_size, size_t alignment, size_t new_size);
FX_MEM_API int32_t fxmem_resource_free(fxmem_resource *self, size_t tag, void *pointer, size_t size,
                                      size_t alignment);
FX_MEM_API void fxmem_resource_info(fxmem_info *out, const fxmem_resource *self);
FX_MEM_API int32_t fxmem_resource_reset(fxmem_resource *self, size_t tag);
FX_MEM_API size_t fxmem_resource_mark(const fxmem_resource *self, size_t tag);
FX_MEM_API int32_t fxmem_resource_restore(fxmem_resource *self, size_t tag, size_t mark);
FX_MEM_API int32_t fxmem_resource_owns(const fxmem_resource *self, const void *pointer, size_t size);
FX_MEM_API int32_t fxmem_resource_is_last(const fxmem_resource *self, const void *pointer,
                                         size_t size);
FX_MEM_API int32_t fxmem_resource_side_of(const fxmem_resource *self, const void *pointer,
                                         size_t size);
FX_MEM_API uint32_t fxmem_resource_pool_create(fxmem_resource *self);
FX_MEM_API int32_t fxmem_resource_pool_destroy(fxmem_resource *self, uint32_t index);
FX_MEM_API void *fxmem_resource_pool_at(const fxmem_resource *self, uint32_t index);
FX_MEM_API uint32_t fxmem_resource_pool_index_of(const fxmem_resource *self, const void *pointer);
FX_MEM_API int32_t fxmem_resource_pool_is_live(const fxmem_resource *self, uint32_t index);
FX_MEM_API uint32_t fxmem_resource_pool_next(const fxmem_resource *self, uint32_t *cursor);
FX_MEM_API int32_t fxmem_resource_set_limit(fxmem_resource *self, size_t category, size_t limit);
FX_MEM_API int32_t fxmem_resource_stats(fxmem_counters *out, const fxmem_resource *self,
                                       size_t category);
FX_MEM_API void fxmem_resource_totals(fxmem_counters *out, const fxmem_resource *self);
FX_MEM_API size_t fxmem_resource_leak_count(const fxmem_resource *self);
FX_MEM_API size_t fxmem_resource_report(char *out, size_t capacity, const fxmem_resource *self,
                                       const char *const *names);
#ifdef __cplusplus
}
#endif
#endif
