// SPDX-License-Identifier: MIT OR Apache-2.0
#include "fluxion_test.h"
#include "fluxion_mem.hpp"
#include <vector>
using namespace fluxion::mem;
int main() {
    FX_REQUIRE(forward(17, 16) == 32 && backward(31, 16) == 16 && padding(17, 16) == 15);
    FX_REQUIRE(size(mib(324) + kib(400)) == "324.4 MiB");
    Arena arena(4096);
    auto a = arena.allocator();
    auto kept = a.allocate(64, 32);
    auto mark = arena.used();
    FX_REQUIRE(arena.owns(kept) && arena.isLastAllocation(kept));
    {
        auto scratch = arena.scope();
        auto p = a.allocate(512, 64);
        p[0] = std::byte{7};
    }
    FX_REQUIRE(arena.used() == mark && arena.highWater() >= mark + 512);
    FX_REQUIRE(a.resize(kept, 128, 32));
    FX_REQUIRE(a.remap(kept, 192, 32));
    a.free(kept, 32);
    arena.reset();
    FX_REQUIRE(arena.used() == 0);
    Stack stack(1024);
    auto front = stack.allocator(Side::front), back = stack.allocator(Side::back);
    auto f = front.allocate(100, 8), b = back.allocate(100, 32);
    FX_REQUIRE(stack.sideOf(f) == Side::front && stack.sideOf(b) == Side::back);
    FX_REQUIRE(!back.resize(b, 200, 32));
    back.free(b, 32);
    front.free(f, 8);
    stack.resetAll();
    FX_REQUIRE(stack.remaining() == 1024);
    FreeList tiny(4);
    FX_REQUIRE(tiny.verify() && tiny.capacity() == 0);
    FreeList list(32768);
    auto alloc = list.allocator();
    {
        MemoryResource resource(alloc);
        std::pmr::vector<int> values(&resource);
        for (int i = 0; i < 500; i++)
            values.push_back(i);
        for (int i = 0; i < 500; i++)
            FX_REQUIRE(values[i] == i);
    }
    FX_REQUIRE(list.verify() && list.used() == 0 && list.blockCount() == 1);
    struct Value {
        int x;
        double y;
    };
    Pool<Value> pool(32);
    for (int i = 0; i < 32; i++) {
        auto p = pool.createWith({i, double(i)});
        FX_REQUIRE(p && pool.indexOf(p) == uint32_t(i));
    }
    FX_REQUIRE(pool.isFull() && !pool.create());
    int sum = 0;
    for (auto &v : pool)
        sum += v.x;
    FX_REQUIRE(sum == 496);
    pool.destroyIndex(4);
    FX_REQUIRE(!pool.isLive(4));
    try {
        pool.destroyIndex(4);
        FX_REQUIRE(false);
    } catch (const std::invalid_argument &) {
    }
    FX_REQUIRE(pool.createIndex() == 4);
    try {
        pool.at(32);
        FX_REQUIRE(false);
    } catch (const std::out_of_range &) {
    }
    alignas(64) std::array<Pool<int>::Slot, 4> slots;
    Pool<int> borrowed(slots);
    FX_REQUIRE(borrowed.createWith(123) && borrowed.at(0)[0] == 123);
    Allocator retained;
    {
        Tracking<2> tracker({}, {"level", "frame"});
        tracker.setLimit(0, 1024);
        {
            Arena child(512, tracker.allocator(0));
            retained = child.allocator();
            FX_REQUIRE(tracker.stats(0).live_bytes == 512);
            FX_REQUIRE(tracker.report().find("level") != std::string::npos);
        }
        FX_REQUIRE(tracker.leakCount() == 1);
    }
    auto block = retained.allocate(32, 16);
    retained.free(block, 16);
    retained = {};
    Tracking<2> tracker;
    tracker.setLimit(1, 64);
    auto ta = tracker.allocator(1);
    auto t = ta.allocate(40, 8);
    FX_REQUIRE(!ta.tryAllocate(32, 8));
    FX_REQUIRE(tracker.stats(1).refused_count == 1);
    ta.free(t, 8);
    tracker.resetCounters();
    FX_REQUIRE(!tracker.leaked() && tracker.limitOf(1) == 64);
    try {
        a.allocate(SIZE_MAX, 16);
        FX_REQUIRE(false);
    } catch (const std::bad_alloc &) {
    }
    try {
        stack.allocator(static_cast<Side>(2));
        FX_REQUIRE(false);
    } catch (const std::invalid_argument &) {
    }
    return fx_test_result("C++ Mem: C-backed allocators, PMR, pool iteration, budgets and parent lifetimes");
}
