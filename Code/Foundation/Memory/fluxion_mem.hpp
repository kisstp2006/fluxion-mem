// SPDX-License-Identifier: MIT OR Apache-2.0
#ifndef FLUXION_MEM_HPP
#define FLUXION_MEM_HPP
#include "fluxion_mem.h"
#include <array>
#include <cstddef>
#include <cstdint>
#include <cstring>
#include <limits>
#include <memory>
#include <memory_resource>
#include <new>
#include <optional>
#include <span>
#include <sstream>
#include <stdexcept>
#include <string>
#include <type_traits>
#include <utility>
namespace fluxion::mem {
enum class Side : uint32_t { front = FX_MEM_FRONT, back = FX_MEM_BACK };
using Counters = fx_mem_counters;
using Info = fx_mem_info;
inline bool isEmpty(const Counters &c) { return c.live_count == 0 && c.live_bytes == 0; }
inline void check(bool ok) {
    if (!ok)
        throw std::invalid_argument("fluxion-mem: invalid operation");
}
inline size_t forward(size_t n, size_t alignment) {
    size_t out;
    check(fx_mem_forward(&out, n, alignment) != 0);
    return out;
}
inline size_t backward(size_t n, size_t alignment) {
    check(fx_mem_valid_alignment(alignment) != 0);
    return fx_mem_backward(n, alignment);
}
inline size_t padding(size_t n, size_t alignment) {
    size_t out;
    check(fx_mem_padding(&out, n, alignment) != 0);
    return out;
}
inline bool isAligned(size_t n, size_t alignment) { return fx_mem_is_aligned(n, alignment) != 0; }
inline size_t stricter(size_t a, size_t b) {
    size_t out = fx_mem_stricter(a, b);
    check(out != 0);
    return out;
}
inline bool owns(std::span<const std::byte> region, const void *p) {
    return fx_mem_owns(region.data(), region.size(), p) != 0;
}
inline bool ownsSlice(std::span<const std::byte> region, std::span<const std::byte> memory) {
    return fx_mem_owns_slice(region.data(), region.size(), memory.data(), memory.size()) != 0;
}
inline std::optional<std::span<std::byte>> alignSlice(std::span<std::byte> buffer,
                                                      size_t alignment) {
    auto skip = padding(reinterpret_cast<uintptr_t>(buffer.data()), alignment);
    if (skip >= buffer.size())
        return std::nullopt;
    return buffer.subspan(skip);
}
inline std::string size(size_t n) {
    char buffer[96];
    auto length = fx_mem_format_size(buffer, sizeof(buffer), n);
    return {buffer, length};
}
inline constexpr size_t kib(size_t n) { return n << 10; }
inline constexpr size_t mib(size_t n) { return n << 20; }
inline constexpr size_t gib(size_t n) { return n << 30; }
using ResourcePtr = std::shared_ptr<fx_mem_resource>;
inline ResourcePtr adopt(fx_mem_resource *p) {
    if (!p)
        throw std::bad_alloc();
    return {p, fx_mem_resource_release};
}
class Allocator {
    ResourcePtr owner_;
    size_t tag_ = 0;

  public:
    Allocator() = default;
    Allocator(ResourcePtr owner, size_t tag) : owner_(std::move(owner)), tag_(tag) {}
    fx_mem_resource *native() const { return owner_.get(); }
    size_t tag() const { return tag_; }
    const ResourcePtr &owner() const { return owner_; }
    std::optional<std::span<std::byte>>
    tryAllocate(size_t bytes, size_t alignment = alignof(std::max_align_t)) const {
        check(fx_mem_valid_alignment(alignment) != 0);
        auto p = fx_mem_resource_alloc(native(), tag_, bytes, alignment);
        if (!p)
            return std::nullopt;
        return std::span<std::byte>(static_cast<std::byte *>(p), bytes);
    }
    std::span<std::byte> allocate(size_t bytes,
                                  size_t alignment = alignof(std::max_align_t)) const {
        auto result = tryAllocate(bytes, alignment);
        if (!result)
            throw std::bad_alloc();
        return *result;
    }
    void free(std::span<std::byte> memory, size_t alignment = alignof(std::max_align_t)) const {
        check(fx_mem_resource_free(native(), tag_, memory.data(), memory.size(), alignment) != 0);
    }
    bool resize(std::span<std::byte> &memory, size_t bytes,
                size_t alignment = alignof(std::max_align_t)) const {
        if (!fx_mem_resource_resize(native(), tag_, memory.data(), memory.size(), alignment, bytes))
            return false;
        memory = {memory.data(), bytes};
        return true;
    }
    bool remap(std::span<std::byte> &memory, size_t bytes,
               size_t alignment = alignof(std::max_align_t)) const {
        auto p =
            fx_mem_resource_remap(native(), tag_, memory.data(), memory.size(), alignment, bytes);
        if (!p)
            return false;
        memory = {static_cast<std::byte *>(p), bytes};
        return true;
    }
    template <class T> std::span<T> allocateArray(size_t count) const {
        if (count > std::numeric_limits<size_t>::max() / sizeof(T))
            throw std::bad_alloc();
        auto block = allocate(count * sizeof(T), alignof(T));
        return {reinterpret_cast<T *>(block.data()), count};
    }
    template <class T> void freeArray(std::span<T> values) const {
        free(std::as_writable_bytes(values), alignof(T));
    }
};
class MemoryResource final : public std::pmr::memory_resource {
    Allocator allocator_;
    void *do_allocate(size_t bytes, size_t alignment) override {
        return allocator_.allocate(bytes, alignment).data();
    }
    void do_deallocate(void *p, size_t bytes, size_t alignment) override {
        allocator_.free({static_cast<std::byte *>(p), bytes}, alignment);
    }
    bool do_is_equal(const std::pmr::memory_resource &other) const noexcept override {
        return this == &other;
    }

  public:
    explicit MemoryResource(Allocator allocator) : allocator_(std::move(allocator)) {}
};
class Scope {
    ResourcePtr owner_;
    size_t tag_, mark_;
    bool active_ = true;

  public:
    Scope(ResourcePtr owner, size_t tag)
        : owner_(std::move(owner)), tag_(tag), mark_(fx_mem_resource_mark(owner_.get(), tag)) {}
    Scope(const Scope &) = delete;
    Scope &operator=(const Scope &) = delete;
    Scope(Scope &&other) noexcept
        : owner_(std::move(other.owner_)), tag_(other.tag_), mark_(other.mark_),
          active_(std::exchange(other.active_, false)) {}
    void end() noexcept {
        if (active_) {
            (void)fx_mem_resource_restore(owner_.get(), tag_, mark_);
            active_ = false;
        }
    }
    ~Scope() { end(); }
};
class Resource {
  protected:
    ResourcePtr owner_;
    explicit Resource(ResourcePtr owner) : owner_(std::move(owner)) {}
    static ResourcePtr create(uint32_t kind, size_t capacity, const Allocator &parent = {},
                              size_t value_size = 0, size_t alignment = 1) {
        return adopt(fx_mem_resource_create(kind, capacity, value_size, alignment, parent.native(),
                                           parent.tag()));
    }

  public:
    Resource(const Resource &) = delete;
    Resource &operator=(const Resource &) = delete;
    Resource(Resource &&) = default;
    Resource &operator=(Resource &&) = default;
    fx_mem_resource *native() const { return owner_.get(); }
    Info info() const {
        Info out;
        fx_mem_resource_info(&out, native());
        return out;
    }
    size_t capacity() const { return info().capacity; }
    size_t used() const { return info().used; }
    size_t highWater() const { return info().high_water; }
    size_t remaining() const { return info().remaining; }
    bool owns(std::span<const std::byte> memory) const {
        return fx_mem_resource_owns(native(), memory.data(), memory.size()) != 0;
    }
};
class Arena final : public Resource {
  public:
    explicit Arena(size_t bytes, const Allocator &parent = {})
        : Resource(create(FX_MEM_ARENA, bytes, parent)) {}
    explicit Arena(std::span<std::byte> buffer)
        : Resource(adopt(fx_mem_resource_borrow(FX_MEM_ARENA, buffer.data(), buffer.size()))) {}
    Allocator allocator() const { return {owner_, 0}; }
    void reset() { check(fx_mem_resource_reset(native(), 0) != 0); }
    size_t mark() const { return fx_mem_resource_mark(native(), 0); }
    void restore(size_t mark) { check(fx_mem_resource_restore(native(), 0, mark) != 0); }
    Scope scope() const { return {owner_, 0}; }
    bool isLastAllocation(std::span<const std::byte> block) const {
        return fx_mem_resource_is_last(native(), block.data(), block.size()) != 0;
    }
};
class Stack final : public Resource {
    static size_t checked(Side side) {
        size_t tag = static_cast<uint32_t>(side);
        check(tag < 2);
        return tag;
    }

  public:
    explicit Stack(size_t bytes, const Allocator &parent = {})
        : Resource(create(FX_MEM_STACK, bytes, parent)) {}
    explicit Stack(std::span<std::byte> buffer)
        : Resource(adopt(fx_mem_resource_borrow(FX_MEM_STACK, buffer.data(), buffer.size()))) {}
    Allocator allocator(Side side) const { return {owner_, checked(side)}; }
    size_t usedBy(Side side) const {
        check(checked(side) < 2);
        return side == Side::front ? info().front_used : info().back_used;
    }
    size_t highWater(Side side) const {
        check(checked(side) < 2);
        return side == Side::front ? info().front_high_water : info().back_high_water;
    }
    void reset(Side side) { check(fx_mem_resource_reset(native(), checked(side)) != 0); }
    void resetAll() {
        reset(Side::front);
        reset(Side::back);
    }
    size_t mark(Side side) const { return fx_mem_resource_mark(native(), checked(side)); }
    void restore(Side side, size_t mark) {
        check(fx_mem_resource_restore(native(), checked(side), mark) != 0);
    }
    Scope scope(Side side) const { return {owner_, checked(side)}; }
    std::optional<Side> sideOf(std::span<const std::byte> memory) const {
        int side = fx_mem_resource_side_of(native(), memory.data(), memory.size());
        return side < 0 ? std::nullopt : std::optional<Side>(static_cast<Side>(side));
    }
};
class FreeList final : public Resource {
  public:
    explicit FreeList(size_t bytes, const Allocator &parent = {})
        : Resource(create(FX_MEM_FREE_LIST, bytes, parent)) {}
    explicit FreeList(std::span<std::byte> buffer)
        : Resource(adopt(fx_mem_resource_borrow(FX_MEM_FREE_LIST, buffer.data(), buffer.size()))) {}
    Allocator allocator() const { return {owner_, 0}; }
    void reset() { check(fx_mem_resource_reset(native(), 0) != 0); }
    size_t freeBytes() const { return remaining(); }
    size_t largestFree() const { return info().largest_free; }
    size_t blockCount() const { return info().block_count; }
    bool verify() const { return fx_mem_resource_verify(native()) != 0; }
    std::string toString() const {
        auto i = info();
        return size(i.used) + " of " + size(i.capacity) + " used, " +
               std::to_string(i.block_count) + " free blocks, largest " + size(i.largest_free);
    }
};
template <class T> class Pool final : public Resource {
    static_assert(std::is_trivially_copyable_v<T> && std::is_trivially_destructible_v<T>,
                  "Pool needs an implicit-lifetime value; it does not run destructors");

  public:
    struct Slot {
        T value;
        uint32_t link;
    };
    using Index = uint32_t;
    static constexpr Index none = FX_MEM_NONE;
    static constexpr size_t max_capacity = FX_MEM_IN_USE;
    explicit Pool(size_t count, const Allocator &parent = {})
        : Resource(Resource::create(FX_MEM_POOL, count, parent, sizeof(T), alignof(T))) {}
    explicit Pool(std::span<Slot> slots)
        : Resource(
              adopt(fx_mem_resource_pool_borrow(slots.data(), slots.size(), sizeof(Slot), sizeof(T),
                                               offsetof(Slot, value), offsetof(Slot, link)))) {}
    size_t live() const { return info().live; }
    size_t available() const { return remaining(); }
    bool isEmpty() const { return live() == 0; }
    bool isFull() const { return available() == 0; }
    size_t bytes() const { return info().bytes; }
    void reset() { check(fx_mem_resource_reset(native(), 0) != 0); }
    std::optional<Index> createIndex() {
        auto i = fx_mem_resource_pool_create(native());
        return i == none ? std::nullopt : std::optional<Index>(i);
    }
    T *create() {
        auto i = createIndex();
        return i ? std::construct_at(at(*i)) : nullptr;
    }
    T *createWith(const T &value) {
        auto i = createIndex();
        return i ? std::construct_at(at(*i), value) : nullptr;
    }
    void destroyIndex(Index i) { check(fx_mem_resource_pool_destroy(native(), i) != 0); }
    void destroy(T *p) { destroyIndex(indexOf(p)); }
    T *at(Index i) {
        auto p = fx_mem_resource_pool_at(native(), i);
        if (!p)
            throw std::out_of_range("pool index");
        return static_cast<T *>(p);
    }
    const T *atConst(Index i) const {
        auto p = fx_mem_resource_pool_at(native(), i);
        if (!p)
            throw std::out_of_range("pool index");
        return static_cast<const T *>(p);
    }
    Index indexOf(const T *p) const {
        auto i = fx_mem_resource_pool_index_of(native(), p);
        check(i != none);
        return i;
    }
    bool isLive(Index i) const { return fx_mem_resource_pool_is_live(native(), i) != 0; }
    bool owns(const T *p) const { return fx_mem_resource_pool_index_of(native(), p) != none; }
    class Iterator {
        ResourcePtr owner_;
        Index cursor_ = 0, index_ = none;

      public:
        explicit Iterator(ResourcePtr owner) : owner_(std::move(owner)) { ++*this; }
        Iterator() = default;
        Iterator &operator++() {
            index_ = fx_mem_resource_pool_next(owner_.get(), &cursor_);
            return *this;
        }
        T &operator*() const {
            return *static_cast<T *>(fx_mem_resource_pool_at(owner_.get(), index_));
        }
        bool operator!=(const Iterator &other) const { return index_ != other.index_; }
    };
    Iterator begin() const { return Iterator(owner_); }
    Iterator end() const { return {}; }
};
template <size_t N> class Tracking final : public Resource {
    std::array<std::string, N> names_;
    static void category(size_t i) {
        if (i >= N)
            throw std::out_of_range("tracking category");
    }

  public:
    explicit Tracking(const Allocator &parent = {}, std::array<std::string, N> names = {})
        : Resource(create(FX_MEM_TRACKING, N, parent)), names_(std::move(names)) {
        for (size_t i = 0; i < N; i++)
            if (names_[i].empty())
                names_[i] = std::to_string(i);
    }
    Allocator allocator(size_t i) const {
        category(i);
        return {owner_, i};
    }
    void setLimit(size_t i, size_t bytes) {
        category(i);
        check(fx_mem_resource_set_limit(native(), i, bytes) != 0);
    }
    size_t limitOf(size_t i) const { return stats(i).limit; }
    Counters stats(size_t i) const {
        category(i);
        Counters out;
        check(fx_mem_resource_stats(&out, native(), i) != 0);
        return out;
    }
    Counters totals() const {
        Counters out;
        fx_mem_resource_totals(&out, native());
        return out;
    }
    size_t leakCount() const { return fx_mem_resource_leak_count(native()); }
    bool leaked() const { return leakCount() != 0; }
    void resetCounters() {
        if (!fx_mem_resource_reset(native(), 0))
            throw std::logic_error("cannot reset counters while allocations are live");
    }
    std::string report() const {
        std::array<const char *, N> names;
        for (size_t i = 0; i < N; i++)
            names[i] = names_[i].c_str();
        size_t n = fx_mem_resource_report(nullptr, 0, native(), names.data());
        std::string output(n, '\0');
        fx_mem_resource_report(output.data(), n + 1, native(), names.data());
        return output;
    }
};
} // namespace fluxion::mem
#endif
