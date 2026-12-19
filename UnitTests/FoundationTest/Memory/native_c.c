// SPDX-License-Identifier: MIT OR Apache-2.0
#include "fluxion_test.h"
#include "fluxion_mem.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
static uint32_t seed = 123456789;
static uint32_t next(void) {
    seed ^= seed << 13;
    seed ^= seed >> 17;
    seed ^= seed << 5;
    return seed;
}
static void exercise_free_list(void) {
    _Alignas(256) unsigned char backing[32768];
    fx_mem_free_list list;
    fx_mem_free_list_init(&list, backing, sizeof(backing));
    struct allocation {
        void *p;
        size_t size;
        unsigned char value;
    } live[128] = {0};
    for (size_t step = 0; step < 30000; step++) {
        size_t i = next() % 128;
        struct allocation *b = &live[i];
        if (b->p) {
            for (size_t j = 0; j < b->size; j++)
                FX_REQUIRE(((unsigned char *)b->p)[j] == b->value);
            if (next() % 3) {
                FX_REQUIRE(fx_mem_free_list_free(&list, b->p, b->size));
                b->p = NULL;
            } else {
                size_t n = 1 + next() % 500;
                if (fx_mem_free_list_resize(&list, b->p, b->size, n)) {
                    size_t common = n < b->size ? n : b->size;
                    for (size_t j = 0; j < common; j++)
                        FX_REQUIRE(((unsigned char *)b->p)[j] == b->value);
                    b->size = n;
                    memset(b->p, b->value, n);
                }
            }
        } else {
            b->size = 1 + next() % 500;
            size_t a = (size_t)1 << (next() % 9);
            b->p = fx_mem_free_list_alloc(&list, b->size, a);
            if (b->p) {
                FX_REQUIRE(fx_mem_is_aligned((uintptr_t)b->p, a));
                b->value = (unsigned char)next();
                memset(b->p, b->value, b->size);
            }
        }
        FX_REQUIRE(fx_mem_free_list_verify(&list));
    }
    for (size_t i = 0; i < 128; i++)
        if (live[i].p)
            FX_REQUIRE(fx_mem_free_list_free(&list, live[i].p, live[i].size));
    FX_REQUIRE(list.used == 0 && fx_mem_free_list_blocks(&list) == 1);
    FX_REQUIRE(fx_mem_free_list_free_bytes(&list) == sizeof(backing));
    void *p = fx_mem_free_list_alloc(&list, 64, 8);
    FX_REQUIRE(p);
    FX_REQUIRE(fx_mem_free_list_free(&list, p, 64));
    FX_REQUIRE(!fx_mem_free_list_free(&list, p, 64));
    FX_REQUIRE(!fx_mem_free_list_alloc(&list, SIZE_MAX, 8));
    FX_REQUIRE(fx_mem_free_list_verify(&list));
}
int main(void) {
    FX_REQUIRE(fx_mem_abi_version() == 1);
    for (size_t n = 0; n < 32; n++) {
        fx_mem_resource *tiny = fx_mem_resource_create(FX_MEM_FREE_LIST, n, 0, 1, NULL, 0);
        FX_REQUIRE(tiny && fx_mem_resource_verify(tiny));
        fx_mem_info info;
        fx_mem_resource_info(&info, tiny);
        FX_REQUIRE(info.capacity == info.remaining);
        fx_mem_resource_release(tiny);
    }
    fx_mem_arena empty_arena;
    fx_mem_arena_init(&empty_arena, NULL, 0);
    FX_REQUIRE(!fx_mem_arena_alloc(&empty_arena, 0, 1));
    fx_mem_free_list empty_list;
    fx_mem_free_list_init(&empty_list, NULL, 0);
    FX_REQUIRE(fx_mem_free_list_verify(&empty_list));
    size_t out = 99;
    FX_REQUIRE(!fx_mem_forward(&out, SIZE_MAX, 16) && out == 99);
    FX_REQUIRE(!fx_mem_forward(&out, 7, 3));
    FX_REQUIRE(fx_mem_forward(&out, 7, 8) && out == 8);
    _Alignas(64) unsigned char backing[2048];
    fx_mem_arena arena;
    fx_mem_arena_init(&arena, backing, sizeof(backing));
    void *p = fx_mem_arena_alloc(&arena, 31, 64);
    FX_REQUIRE(p == backing);
    FX_REQUIRE(!fx_mem_arena_alloc(&arena, SIZE_MAX, 1));
    FX_REQUIRE(arena.used == 31);
    FX_REQUIRE(fx_mem_arena_resize(&arena, p, 31, 100));
    FX_REQUIRE(fx_mem_arena_free(&arena, p, 100));
    FX_REQUIRE(arena.used == 0 && arena.high_water == 100);
    fx_mem_stack stack;
    fx_mem_stack_init(&stack, backing, sizeof(backing));
    void *f = fx_mem_stack_alloc(&stack, FX_MEM_FRONT, 100, 64),
         *b = fx_mem_stack_alloc(&stack, FX_MEM_BACK, 100, 64);
    FX_REQUIRE(f && b && f < b);
    FX_REQUIRE(fx_mem_stack_side_of(&stack, f, 100) == FX_MEM_FRONT);
    FX_REQUIRE(!fx_mem_stack_resize(&stack, FX_MEM_BACK, b, 100, 200));
    FX_REQUIRE(fx_mem_stack_free(&stack, FX_MEM_FRONT, f, 100));
    FX_REQUIRE(fx_mem_stack_free(&stack, FX_MEM_BACK, b, 100));
    size_t stride, link;
    FX_REQUIRE(fx_mem_pool_layout(&stride, &link, 3, 1));
    fx_mem_pool pool;
    FX_REQUIRE(fx_mem_pool_init(&pool, backing, 8, stride, 3, 0, link));
    uint32_t ids[8];
    for (size_t i = 0; i < 8; i++) {
        ids[i] = fx_mem_pool_create(&pool);
        FX_REQUIRE(ids[i] == i);
        FX_REQUIRE(fx_mem_pool_index_of(&pool, fx_mem_pool_at(&pool, ids[i])) == ids[i]);
    }
    FX_REQUIRE(fx_mem_pool_create(&pool) == FX_MEM_NONE);
    FX_REQUIRE(!fx_mem_pool_destroy(&pool, 8));
    FX_REQUIRE(fx_mem_pool_destroy(&pool, 3));
    FX_REQUIRE(!fx_mem_pool_destroy(&pool, 3));
    FX_REQUIRE(fx_mem_pool_create(&pool) == 3);
    FX_REQUIRE(!fx_mem_pool_at(&pool, 8));
    fx_mem_resource *parent = fx_mem_resource_create(FX_MEM_TRACKING, 2, 0, 0, NULL, 0);
    FX_REQUIRE(parent);
    FX_REQUIRE(fx_mem_resource_set_limit(parent, 0, 4096));
    fx_mem_resource *child = fx_mem_resource_create(FX_MEM_ARENA, 1024, 0, 0, parent, 0);
    FX_REQUIRE(child);
    fx_mem_counters stats;
    FX_REQUIRE(fx_mem_resource_stats(&stats, parent, 0) && stats.live_bytes == 1024);
    fx_mem_resource_release(parent);
    p = fx_mem_resource_alloc(child, 0, 128, 32);
    FX_REQUIRE(p);
    FX_REQUIRE(fx_mem_resource_free(child, 0, p, 128, 32));
    fx_mem_resource_release(child);
    exercise_free_list();
    return fx_test_result("C Mem: overflow checks, allocator invariants, pool validation and 30000 randomized "
                          "operations");
}
