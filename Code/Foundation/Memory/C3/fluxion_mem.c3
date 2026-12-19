// SPDX-License-Identifier: MIT OR Apache-2.0
<*
 Fluxion Mem for C3: arenas, double-ended stacks, free lists, pools and
 tracking, through the C core (../fluxion_mem.h). Link the static
 library (`zig build native` -> zig-out/lib/fluxion_mem_static.lib or
 libfluxion_mem_static.a) or the shared one.

 Each allocator is a struct over memory the caller owns; a block is a slice,
 and what is given back is the slice that was handed out:

 ```c3
 import fluxion::foundation::mem;

 char[4096] backing;
 mem::Arena arena;
 arena.init(&backing);
 char[] block = arena.alloc(256)!;
 block = arena.resize(block, 512)!;
 arena.reset();
 ```

 A `Resource` is the same allocators made and owned by the core, with a
 parent, a reference count and tracking. Allocators are single-threaded.
*>
module fluxion::foundation::mem;

// ------------------------------------------------------------------- C ABI

const uint ABI_VERSION = 1;
<* No pool slot. *>
const uint NONE = uint::max;
const uint IN_USE = uint::max - 1;

constset Kind : uint
{
	ARENA = 0,
	STACK,
	FREE_LIST,
	POOL,
	TRACKING,
}

constset Side : inline uint
{
	FRONT = 0,
	BACK,
}

struct Arena
{
	char* buffer;
	usz capacity, used, high_water;
}

struct Stack
{
	char* buffer;
	usz capacity, front_used, back_used, front_high_water, back_high_water;
}

struct Node
{
	usz size;
	Node* next;
}

struct FreeList
{
	char* buffer;
	usz capacity;
	Node* first;
	usz used, high_water;
}

<*
 Fixed-size slots, by index. Each slot holds the value and a uint link at
 the offsets given; `pool_layout` works out a stride for them.
*>
struct Pool
{
	char* slots;
	usz capacity, stride, value_size, value_offset, link_offset;
	uint first_free;
	usz live, high_water;
}

struct Counters
{
	usz live_bytes, live_count, peak_bytes, total_bytes, total_count, refused_count, limit;
}

alias AllocFn = fn void*(void* context, usz tag, usz size, usz alignment, uptr return_address);
alias ResizeFn = fn int(void* context, usz tag, void* pointer, usz old_size, usz alignment, usz new_size, uptr return_address);
alias RemapFn = fn void*(void* context, usz tag, void* pointer, usz old_size, usz alignment, usz new_size, uptr return_address);
alias FreeFn = fn void(void* context, usz tag, void* pointer, usz size, usz alignment, uptr return_address);

<* fx_mem_allocator: what a `Tracking` passes its calls on to. *>
struct CAllocator
{
	void* context;
	usz tag;
	AllocFn alloc;
	ResizeFn resize;
	RemapFn remap;
	FreeFn free;
}

<* Counts, and limits, what goes through to a child allocator, per category. *>
struct Tracking
{
	CAllocator child;
	Counters* counters;
	usz count;
}

struct Info
{
	usz capacity, used, high_water, remaining, front_used, back_used, front_high_water,
		back_high_water, live, largest_free, block_count, bytes;
}

<* An allocator the core made and owns. *>
typedef Resource = void;

extern fn uint fx_mem_abi_version();
extern fn int fx_mem_poison_enabled();
extern fn int fx_mem_valid_alignment(usz alignment);
extern fn int fx_mem_forward(usz* out, usz value, usz alignment);
extern fn usz fx_mem_backward(usz value, usz alignment);
extern fn int fx_mem_is_aligned(usz value, usz alignment);
extern fn int fx_mem_padding(usz* out, usz value, usz alignment);
extern fn usz fx_mem_stricter(usz a, usz b);
extern fn int fx_mem_owns(void* region, usz length, void* pointer);
extern fn int fx_mem_owns_slice(void* region, usz length, void* pointer, usz size);
extern fn usz fx_mem_format_size(char* out, usz capacity, usz bytes);
extern fn void fx_mem_arena_init(Arena* out, void* buffer, usz capacity);
extern fn void* fx_mem_arena_alloc(Arena* self, usz size, usz alignment);
extern fn int fx_mem_arena_resize(Arena* self, void* pointer, usz old_size, usz new_size);
extern fn int fx_mem_arena_free(Arena* self, void* pointer, usz size);
extern fn void fx_mem_arena_reset(Arena* self);
extern fn void fx_mem_arena_restore(Arena* self, usz mark);
extern fn int fx_mem_arena_is_last(Arena* self, void* pointer, usz size);
extern fn void fx_mem_stack_init(Stack* out, void* buffer, usz capacity);
extern fn void* fx_mem_stack_alloc(Stack* self, Side side, usz size, usz alignment);
extern fn int fx_mem_stack_resize(Stack* self, Side side, void* pointer, usz old_size, usz new_size);
extern fn int fx_mem_stack_free(Stack* self, Side side, void* pointer, usz size);
extern fn void fx_mem_stack_reset(Stack* self, Side side);
extern fn void fx_mem_stack_restore(Stack* self, Side side, usz mark);
extern fn int fx_mem_stack_side_of(Stack* self, void* pointer, usz size);
extern fn void fx_mem_free_list_init(FreeList* out, void* buffer, usz capacity);
extern fn void fx_mem_free_list_init_aligned(FreeList* out, void* buffer, usz capacity);
extern fn void* fx_mem_free_list_alloc(FreeList* self, usz size, usz alignment);
extern fn int fx_mem_free_list_resize(FreeList* self, void* pointer, usz old_size, usz new_size);
extern fn int fx_mem_free_list_free(FreeList* self, void* pointer, usz size);
extern fn void fx_mem_free_list_reset(FreeList* self);
extern fn usz fx_mem_free_list_capacity(FreeList* self);
extern fn usz fx_mem_free_list_free_bytes(FreeList* self);
extern fn usz fx_mem_free_list_largest(FreeList* self);
extern fn usz fx_mem_free_list_blocks(FreeList* self);
extern fn int fx_mem_free_list_verify(FreeList* self);
extern fn void* fx_mem_free_list_alloc_near(FreeList* self, usz size, usz alignment, Node** finger);
extern fn int fx_mem_free_list_resize_near(FreeList* self, void* pointer, usz old_size, usz new_size, Node** finger);
extern fn int fx_mem_free_list_free_near(FreeList* self, void* pointer, usz size, Node** finger);
extern fn int fx_mem_pool_layout(usz* stride, usz* link_offset, usz value_size, usz alignment);
extern fn int fx_mem_pool_init(Pool* out, void* slots, usz count, usz stride, usz value_size, usz value_offset, usz link_offset);
extern fn void fx_mem_pool_reset(Pool* self);
extern fn uint fx_mem_pool_create(Pool* self);
extern fn int fx_mem_pool_destroy(Pool* self, uint index);
extern fn void* fx_mem_pool_at(Pool* self, uint index);
extern fn uint fx_mem_pool_index_of(Pool* self, void* pointer);
extern fn int fx_mem_pool_is_live(Pool* self, uint index);
extern fn uint fx_mem_pool_next(Pool* self, uint* cursor);
extern fn void fx_mem_tracking_init(Tracking* out, CAllocator* child, Counters* counters, usz count);
extern fn void* fx_mem_tracking_alloc(Tracking* self, usz category, usz size, usz alignment, uptr return_address);
extern fn int fx_mem_tracking_resize(Tracking* self, usz category, void* pointer, usz old_size, usz alignment, usz new_size, uptr return_address);
extern fn void* fx_mem_tracking_remap(Tracking* self, usz category, void* pointer, usz old_size, usz alignment, usz new_size, uptr return_address);
extern fn int fx_mem_tracking_free(Tracking* self, usz category, void* pointer, usz size, usz alignment, uptr return_address);
extern fn int fx_mem_tracking_set_limit(Tracking* self, usz category, usz limit);
extern fn void fx_mem_tracking_totals(Counters* out, Tracking* self);
extern fn usz fx_mem_tracking_leak_count(Tracking* self);
extern fn int fx_mem_tracking_reset(Tracking* self);
extern fn usz fx_mem_tracking_report(char* out, usz capacity, Tracking* self, ZString* names);
extern fn Resource* fx_mem_resource_create(Kind kind, usz capacity, usz value_size, usz alignment, Resource* parent, usz parent_tag);
extern fn Resource* fx_mem_resource_borrow(Kind kind, void* buffer, usz capacity);
extern fn Resource* fx_mem_resource_pool_borrow(void* slots, usz count, usz stride, usz value_size, usz value_offset, usz link_offset);
extern fn int fx_mem_resource_verify(Resource* self);
extern fn void fx_mem_resource_retain(Resource* self);
extern fn void fx_mem_resource_release(Resource* self);
extern fn void* fx_mem_resource_alloc(Resource* self, usz tag, usz size, usz alignment);
extern fn int fx_mem_resource_resize(Resource* self, usz tag, void* pointer, usz old_size, usz alignment, usz new_size);
extern fn void* fx_mem_resource_remap(Resource* self, usz tag, void* pointer, usz old_size, usz alignment, usz new_size);
extern fn int fx_mem_resource_free(Resource* self, usz tag, void* pointer, usz size, usz alignment);
extern fn void fx_mem_resource_info(Info* out, Resource* self);
extern fn int fx_mem_resource_reset(Resource* self, usz tag);
extern fn usz fx_mem_resource_mark(Resource* self, usz tag);
extern fn int fx_mem_resource_restore(Resource* self, usz tag, usz mark);
extern fn int fx_mem_resource_owns(Resource* self, void* pointer, usz size);
extern fn int fx_mem_resource_is_last(Resource* self, void* pointer, usz size);
extern fn int fx_mem_resource_side_of(Resource* self, void* pointer, usz size);
extern fn uint fx_mem_resource_pool_create(Resource* self);
extern fn int fx_mem_resource_pool_destroy(Resource* self, uint index);
extern fn void* fx_mem_resource_pool_at(Resource* self, uint index);
extern fn uint fx_mem_resource_pool_index_of(Resource* self, void* pointer);
extern fn int fx_mem_resource_pool_is_live(Resource* self, uint index);
extern fn uint fx_mem_resource_pool_next(Resource* self, uint* cursor);
extern fn int fx_mem_resource_set_limit(Resource* self, usz category, usz limit);
extern fn int fx_mem_resource_stats(Counters* out, Resource* self, usz category);
extern fn void fx_mem_resource_totals(Counters* out, Resource* self);
extern fn usz fx_mem_resource_leak_count(Resource* self);
extern fn usz fx_mem_resource_report(char* out, usz capacity, Resource* self, ZString* names);

// ------------------------------------------------------------------ status

excuse
{
	OUT_OF_MEMORY,
	INVALID_ARGUMENT,
	NO_SPACE,
}

<* What came back from an alloc: the block, or OUT_OF_MEMORY. *>
macro char[]? @block(void* pointer, usz size) @local
{
	if (!pointer) return OUT_OF_MEMORY~;
	return ((char*)pointer)[:size];
}

<* Text the core wrote: all of it, or NO_SPACE (`out` then holds what fitted). *>
macro String? @text(char[] out, usz needed) @local
{
	if (needed >= out.len) return NO_SPACE~;
	return (String)out[:needed];
}

macro Side? @side(int side) @local
{
	if (side < 0) return INVALID_ARGUMENT~;
	return (Side)side;
}

fn uint abi_version() => fx_mem_abi_version();
<* Whether freed memory is overwritten (debug builds of the core). *>
fn bool poison_enabled() => fx_mem_poison_enabled() != 0;

// -------------------------------------------------------------- alignment

fn bool valid_alignment(usz alignment) => fx_mem_valid_alignment(alignment) != 0;
<* `value` rounded up to `alignment`. *>
fn usz? align_forward(usz value, usz alignment)
{
	usz out;
	if (!fx_mem_forward(&out, value, alignment)) return INVALID_ARGUMENT~;
	return out;
}
fn usz align_backward(usz value, usz alignment) => fx_mem_backward(value, alignment);
fn bool is_aligned(usz value, usz alignment) => fx_mem_is_aligned(value, alignment) != 0;
<* The bytes from `value` up to `alignment`. *>
fn usz? padding(usz value, usz alignment)
{
	usz out;
	if (!fx_mem_padding(&out, value, alignment)) return INVALID_ARGUMENT~;
	return out;
}
fn usz stricter(usz a, usz b) => fx_mem_stricter(a, b);
fn bool owns(char[] region, void* pointer) => fx_mem_owns(region.ptr, region.len, pointer) != 0;
fn bool owns_slice(char[] region, char[] block) => fx_mem_owns_slice(region.ptr, region.len, block.ptr, block.len) != 0;
<* "324.4 MiB" and the like, written into `out`. *>
fn String? format_size(char[] out, usz bytes) => @text(out, fx_mem_format_size(out.ptr, out.len, bytes));

// ------------------------------------------------------------------ arena

fn void Arena.init(&self, char[] buffer) => fx_mem_arena_init(self, buffer.ptr, buffer.len);
fn char[]? Arena.alloc(&self, usz size, usz alignment = 16) => @block(fx_mem_arena_alloc(self, size, alignment), size);
<* Only the last block can grow; the same block, `new_size` long. *>
fn char[]? Arena.resize(&self, char[] block, usz new_size)
{
	if (!fx_mem_arena_resize(self, block.ptr, block.len, new_size)) return OUT_OF_MEMORY~;
	return block.ptr[:new_size];
}
<* Only the last block is given back; false for any other. *>
fn bool Arena.free(&self, char[] block) => fx_mem_arena_free(self, block.ptr, block.len) != 0;
fn void Arena.reset(&self) => fx_mem_arena_reset(self);
<* Back to a mark, which is what `used` was. *>
fn void Arena.restore(&self, usz mark) => fx_mem_arena_restore(self, mark);
fn bool Arena.is_last(&self, char[] block) => fx_mem_arena_is_last(self, block.ptr, block.len) != 0;

// ------------------------------------------------------------------ stack

fn void Stack.init(&self, char[] buffer) => fx_mem_stack_init(self, buffer.ptr, buffer.len);
fn char[]? Stack.alloc(&self, Side side, usz size, usz alignment = 16) => @block(fx_mem_stack_alloc(self, side, size, alignment), size);
fn char[]? Stack.resize(&self, Side side, char[] block, usz new_size)
{
	if (!fx_mem_stack_resize(self, side, block.ptr, block.len, new_size)) return OUT_OF_MEMORY~;
	return block.ptr[:new_size];
}
fn bool Stack.free(&self, Side side, char[] block) => fx_mem_stack_free(self, side, block.ptr, block.len) != 0;
fn void Stack.reset(&self, Side side) => fx_mem_stack_reset(self, side);
fn void Stack.restore(&self, Side side, usz mark) => fx_mem_stack_restore(self, side, mark);
<* The side a block is on; INVALID_ARGUMENT for one not in this stack. *>
fn Side? Stack.side_of(&self, char[] block) => @side(fx_mem_stack_side_of(self, block.ptr, block.len));

// -------------------------------------------------------------- free list

fn void FreeList.init(&self, char[] buffer) => fx_mem_free_list_init(self, buffer.ptr, buffer.len);
<* Keeps the exact backing length, for freeing an aligned parent allocation. *>
fn void FreeList.init_aligned(&self, char[] buffer) => fx_mem_free_list_init_aligned(self, buffer.ptr, buffer.len);
fn char[]? FreeList.alloc(&self, usz size, usz alignment = 16) => @block(fx_mem_free_list_alloc(self, size, alignment), size);
fn char[]? FreeList.resize(&self, char[] block, usz new_size)
{
	if (!fx_mem_free_list_resize(self, block.ptr, block.len, new_size)) return OUT_OF_MEMORY~;
	return block.ptr[:new_size];
}
fn bool FreeList.free(&self, char[] block) => fx_mem_free_list_free(self, block.ptr, block.len) != 0;
<*
 The same, starting the walk from `*finger` (start it null): found sooner
 when calls land near each other. Once used, every change to the list goes
 through these with it, or it is set back to null.
*>
fn char[]? FreeList.alloc_near(&self, Node** finger, usz size, usz alignment = 16)
	=> @block(fx_mem_free_list_alloc_near(self, size, alignment, finger), size);
fn char[]? FreeList.resize_near(&self, Node** finger, char[] block, usz new_size)
{
	if (!fx_mem_free_list_resize_near(self, block.ptr, block.len, new_size, finger)) return OUT_OF_MEMORY~;
	return block.ptr[:new_size];
}
fn bool FreeList.free_near(&self, Node** finger, char[] block) => fx_mem_free_list_free_near(self, block.ptr, block.len, finger) != 0;
fn void FreeList.reset(&self) => fx_mem_free_list_reset(self);
<* The bytes it can hand out, all told. *>
fn usz FreeList.usable(&self) => fx_mem_free_list_capacity(self);
fn usz FreeList.free_bytes(&self) => fx_mem_free_list_free_bytes(self);
fn usz FreeList.largest(&self) => fx_mem_free_list_largest(self);
fn usz FreeList.blocks(&self) => fx_mem_free_list_blocks(self);
fn bool FreeList.verify(&self) => fx_mem_free_list_verify(self) != 0;

// ------------------------------------------------------------------- pool

struct PoolLayout
{
	usz stride;
	usz link_offset;
}

<* A slot for a value of `value_size` at offset 0, and where its link goes. *>
fn PoolLayout? pool_layout(usz value_size, usz alignment)
{
	PoolLayout l;
	if (!fx_mem_pool_layout(&l.stride, &l.link_offset, value_size, alignment)) return INVALID_ARGUMENT~;
	return l;
}

fn void? Pool.init(&self, void* slots, usz count, usz stride, usz value_size, usz value_offset, usz link_offset)
{
	if (!fx_mem_pool_init(self, slots, count, stride, value_size, value_offset, link_offset)) return INVALID_ARGUMENT~;
}
fn void Pool.reset(&self) => fx_mem_pool_reset(self);
<* A free slot's index; OUT_OF_MEMORY when every one is live. *>
fn uint? Pool.create(&self)
{
	uint i = fx_mem_pool_create(self);
	if (i == NONE) return OUT_OF_MEMORY~;
	return i;
}
fn bool Pool.destroy(&self, uint index) => fx_mem_pool_destroy(self, index) != 0;
<* The value of a live slot; null for any other. *>
fn void* Pool.at(&self, uint index) => fx_mem_pool_at(self, index);
<* NONE for a pointer that is not a live slot's value. *>
fn uint Pool.index_of(&self, void* pointer) => fx_mem_pool_index_of(self, pointer);
fn bool Pool.is_live(&self, uint index) => fx_mem_pool_is_live(self, index) != 0;
<* The live slot at or after `*cursor` (start it at 0), moving it on; NONE at the end. *>
fn uint Pool.next(&self, uint* cursor) => fx_mem_pool_next(self, cursor);

// --------------------------------------------------------------- tracking

<* `counters` holds one category each; it and `child` must outlive the tracking. *>
fn void Tracking.init(&self, CAllocator* child, Counters[] counters) => fx_mem_tracking_init(self, child, counters.ptr, counters.len);
fn char[]? Tracking.alloc(&self, usz category, usz size, usz alignment = 16, uptr return_address = 0)
	=> @block(fx_mem_tracking_alloc(self, category, size, alignment, return_address), size);
fn char[]? Tracking.resize(&self, usz category, char[] block, usz new_size, usz alignment = 16, uptr return_address = 0)
{
	if (!fx_mem_tracking_resize(self, category, block.ptr, block.len, alignment, new_size, return_address)) return OUT_OF_MEMORY~;
	return block.ptr[:new_size];
}
<* Resized, moving it if it must. *>
fn char[]? Tracking.remap(&self, usz category, char[] block, usz new_size, usz alignment = 16, uptr return_address = 0)
	=> @block(fx_mem_tracking_remap(self, category, block.ptr, block.len, alignment, new_size, return_address), new_size);
fn bool Tracking.free(&self, usz category, char[] block, usz alignment = 16, uptr return_address = 0)
	=> fx_mem_tracking_free(self, category, block.ptr, block.len, alignment, return_address) != 0;
<* The most a category may hold at once; 0 for no limit. *>
fn bool Tracking.set_limit(&self, usz category, usz limit) => fx_mem_tracking_set_limit(self, category, limit) != 0;
fn Counters Tracking.totals(&self)
{
	Counters c;
	fx_mem_tracking_totals(&c, self);
	return c;
}
<* The categories still holding memory. *>
fn usz Tracking.leak_count(&self) => fx_mem_tracking_leak_count(self);
<* Counters back to zero, limits kept; false while anything is live. *>
fn bool Tracking.reset(&self) => fx_mem_tracking_reset(self) != 0;
<* A table of the categories, named by `names` (one per category) or by number. *>
fn String? Tracking.report(&self, char[] out, ZString* names = null)
	=> @text(out, fx_mem_tracking_report(out.ptr, out.len, self, names));

// --------------------------------------------------------------- resource

<*
 A `kind` of `capacity` bytes (a pool: of `capacity` values of `value_size`;
 tracking: of `capacity` categories), from `parent`'s `parent_tag` or the
 heap. Release it when done.
*>
fn Resource*? resource_create(Kind kind, usz capacity, usz value_size = 0, usz alignment = 16, Resource* parent = null, usz parent_tag = 0)
{
	Resource* r = fx_mem_resource_create(kind, capacity, value_size, alignment, parent, parent_tag);
	if (!r) return OUT_OF_MEMORY~;
	return r;
}

<* An arena, stack or free list over the caller's buffer. *>
fn Resource*? resource_borrow(Kind kind, char[] buffer)
{
	Resource* r = fx_mem_resource_borrow(kind, buffer.ptr, buffer.len);
	if (!r) return OUT_OF_MEMORY~;
	return r;
}

fn Resource*? resource_pool_borrow(void* slots, usz count, usz stride, usz value_size, usz value_offset, usz link_offset)
{
	Resource* r = fx_mem_resource_pool_borrow(slots, count, stride, value_size, value_offset, link_offset);
	if (!r) return OUT_OF_MEMORY~;
	return r;
}

fn bool Resource.verify(&self) => fx_mem_resource_verify(self) != 0;
fn void Resource.retain(&self) => fx_mem_resource_retain(self);
fn void Resource.release(&self) => fx_mem_resource_release(self);
<* `tag`: a stack's Side, a tracking's category, 0 otherwise. *>
fn char[]? Resource.alloc(&self, usz tag, usz size, usz alignment = 16) => @block(fx_mem_resource_alloc(self, tag, size, alignment), size);
fn char[]? Resource.resize(&self, usz tag, char[] block, usz new_size, usz alignment = 16)
{
	if (!fx_mem_resource_resize(self, tag, block.ptr, block.len, alignment, new_size)) return OUT_OF_MEMORY~;
	return block.ptr[:new_size];
}
fn char[]? Resource.remap(&self, usz tag, char[] block, usz new_size, usz alignment = 16)
	=> @block(fx_mem_resource_remap(self, tag, block.ptr, block.len, alignment, new_size), new_size);
fn bool Resource.free(&self, usz tag, char[] block, usz alignment = 16) => fx_mem_resource_free(self, tag, block.ptr, block.len, alignment) != 0;
fn Info Resource.info(&self)
{
	Info i;
	fx_mem_resource_info(&i, self);
	return i;
}
fn bool Resource.reset(&self, usz tag = 0) => fx_mem_resource_reset(self, tag) != 0;
fn usz Resource.mark(&self, usz tag = 0) => fx_mem_resource_mark(self, tag);
fn bool Resource.restore(&self, usz mark, usz tag = 0) => fx_mem_resource_restore(self, tag, mark) != 0;
fn bool Resource.owns(&self, char[] block) => fx_mem_resource_owns(self, block.ptr, block.len) != 0;
fn bool Resource.is_last(&self, char[] block) => fx_mem_resource_is_last(self, block.ptr, block.len) != 0;
fn Side? Resource.side_of(&self, char[] block) => @side(fx_mem_resource_side_of(self, block.ptr, block.len));
fn uint? Resource.pool_create(&self)
{
	uint i = fx_mem_resource_pool_create(self);
	if (i == NONE) return OUT_OF_MEMORY~;
	return i;
}
fn bool Resource.pool_destroy(&self, uint index) => fx_mem_resource_pool_destroy(self, index) != 0;
fn void* Resource.pool_at(&self, uint index) => fx_mem_resource_pool_at(self, index);
fn uint Resource.pool_index_of(&self, void* pointer) => fx_mem_resource_pool_index_of(self, pointer);
fn bool Resource.pool_is_live(&self, uint index) => fx_mem_resource_pool_is_live(self, index) != 0;
fn uint Resource.pool_next(&self, uint* cursor) => fx_mem_resource_pool_next(self, cursor);
fn bool Resource.set_limit(&self, usz category, usz limit) => fx_mem_resource_set_limit(self, category, limit) != 0;
fn Counters? Resource.stats(&self, usz category)
{
	Counters c;
	if (!fx_mem_resource_stats(&c, self, category)) return INVALID_ARGUMENT~;
	return c;
}
fn Counters Resource.totals(&self)
{
	Counters c;
	fx_mem_resource_totals(&c, self);
	return c;
}
fn usz Resource.leak_count(&self) => fx_mem_resource_leak_count(self);
fn String? Resource.report(&self, char[] out, ZString* names = null)
	=> @text(out, fx_mem_resource_report(out.ptr, out.len, self, names));
