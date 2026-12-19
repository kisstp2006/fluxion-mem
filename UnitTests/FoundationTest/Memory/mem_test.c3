// SPDX-License-Identifier: MIT OR Apache-2.0
// The C3 module against what native_c.c and the Zig tests pin. Run
// with `zig build test-c3 -Dc3c=<path to c3c>`.
module fluxion::foundation::mem::tests;
import fluxion::foundation::mem;
import std::core::test;

fn void alignment() @test
{
	assert(mem::abi_version() == mem::ABI_VERSION);
	test::@error(mem::align_forward(usz::max, 16), mem::INVALID_ARGUMENT);
	test::@error(mem::align_forward(7, 3), mem::INVALID_ARGUMENT);
	assert(mem::align_forward(7, 8)!! == 8 && mem::padding(7, 8)!! == 1);
	assert(mem::align_backward(15, 8) == 8 && mem::is_aligned(16, 8) && mem::stricter(4, 16) == 16);
	char[16] region;
	assert(mem::owns(&region, &region[15]) && !mem::owns_slice(&region, ((char*)&region)[8:9]));
	char[32] text;
	test::@check(mem::format_size(&text, 1536)!! == "1.5 KiB", "KiB");
	test::@check(mem::format_size(&text, 340_123_456)!! == "324.4 MiB", "MiB");
	test::@error(mem::format_size(text[:4], 1536), mem::NO_SPACE);
}

fn void arena_and_stack() @test
{
	char[2048] backing @align(64);
	mem::Arena arena;
	arena.init(&backing);
	char[] p = arena.alloc(31, 64)!!;
	assert(p.ptr == &backing[0] && arena.used == 31);
	test::@error(arena.alloc(usz::max, 1), mem::OUT_OF_MEMORY);
	p = arena.resize(p, 100)!!;
	assert(p.len == 100 && arena.is_last(p));
	assert(arena.free(p));
	assert(arena.used == 0 && arena.high_water == 100);

	mem::Stack stack;
	stack.init(&backing);
	char[] f = stack.alloc(FRONT, 100, 64)!!;
	char[] b = stack.alloc(BACK, 100, 64)!!;
	assert(f.ptr < b.ptr && stack.side_of(f)!! == FRONT);
	test::@error(stack.resize(BACK, b, 200), mem::OUT_OF_MEMORY);
	assert(stack.free(FRONT, f) && stack.free(BACK, b));
}

fn void free_list() @test
{
	char[32768] backing @align(256);
	mem::FreeList list;
	list.init(&backing);
	char[] a = list.alloc(64, 8)!!;
	char[] b = list.alloc(100, 32)!!;
	assert(mem::is_aligned((usz)b.ptr, 32));
	b = list.resize(b, 50)!!;
	assert(list.free(a) && !list.free(a));
	assert(list.free(b));
	test::@error(list.alloc(usz::max, 8), mem::OUT_OF_MEMORY);
	assert(list.verify() && list.used == 0 && list.blocks() == 1);
	assert(list.free_bytes() == backing.len && list.usable() == backing.len);

	mem::Node* finger;
	char[] c = list.alloc_near(&finger, 128)!!;
	assert(list.free_near(&finger, c) && list.verify());
}

fn void pool() @test
{
	char[2048] backing @align(64);
	mem::PoolLayout layout = mem::pool_layout(3, 1)!!;
	mem::Pool pool;
	pool.init(&backing, 8, layout.stride, 3, 0, layout.link_offset)!!;
	for (uint i = 0; i < 8; i++)
	{
		assert(pool.create()!! == i);
		assert(pool.index_of(pool.at(i)) == i);
	}
	test::@error(pool.create(), mem::OUT_OF_MEMORY);
	assert(!pool.destroy(8) && pool.destroy(3) && !pool.destroy(3));
	assert(pool.create()!! == 3);
	assert(pool.at(8) == null);
	uint cursor = 0;
	int live = 0;
	while (pool.next(&cursor) != mem::NONE) live++;
	assert(live == 8);
}

// A child for a Tracking: a free list's calls.
fn void* child_alloc(void* list, usz tag, usz size, usz alignment, uptr ra) => mem::fx_mem_free_list_alloc(list, size, alignment);
fn int child_resize(void* list, usz tag, void* p, usz old, usz alignment, usz size, uptr ra) => mem::fx_mem_free_list_resize(list, p, old, size);
fn void child_free(void* list, usz tag, void* p, usz size, usz alignment, uptr ra) => (void)mem::fx_mem_free_list_free(list, p, size);

fn void tracking() @test
{
	char[48 * 1024] backing @align(64);
	mem::FreeList list;
	list.init(&backing);
	mem::CAllocator child = { &list, 0, &child_alloc, &child_resize, null, &child_free };
	mem::Counters[2] counters;
	mem::Tracking tracking;
	tracking.init(&child, &counters);
	assert(tracking.set_limit(0, 40 * 1024) && !tracking.set_limit(2, 0));
	char[] t = tracking.alloc(0, 30 * 1024)!!;
	char[] m = tracking.alloc(1, 6 * 1024)!!;
	test::@error(tracking.alloc(0, 20 * 1024), mem::OUT_OF_MEMORY);
	assert(counters[0].live_bytes == 30 * 1024 && counters[0].refused_count == 1);
	assert(tracking.totals().live_bytes == 36 * 1024 && tracking.leak_count() == 2);

	char[2048] text;
	ZString[2] names = { "textures", "meshes" };
	String report = tracking.report(&text, &names)!!;
	test::@check(report.contains("textures") && report.contains("meshes"), "names");
	test::@check(report.contains("30.0 KiB") && report.contains("6.0 KiB") && report.contains("40.0 KiB"), "sizes");
	test::@check(report.contains("2 of 2 categories"), "leaks");

	assert(!tracking.reset());
	assert(tracking.free(0, t) && tracking.free(1, m));
	assert(tracking.leak_count() == 0 && tracking.reset());
}

fn void resources() @test
{
	for (usz n = 0; n < 32; n++)
	{
		mem::Resource* tiny = mem::resource_create(FREE_LIST, n, 0, 1)!!;
		assert(tiny.verify());
		mem::Info info = tiny.info();
		assert(info.capacity == info.remaining);
		tiny.release();
	}
	mem::Resource* parent = mem::resource_create(TRACKING, 2, 0, 0)!!;
	assert(parent.set_limit(0, 4096));
	mem::Resource* child = mem::resource_create(ARENA, 1024, 0, 0, parent, 0)!!;
	assert(parent.stats(0)!!.live_bytes == 1024);
	test::@error(parent.stats(5), mem::INVALID_ARGUMENT);
	parent.release();
	usz mark = child.mark();
	char[] p = child.alloc(0, 128, 32)!!;
	assert(child.owns(p) && child.is_last(p));
	assert(child.restore(mark) && child.info().used == 0);
	p = child.alloc(0, 128, 32)!!;
	assert(child.free(0, p, 32));
	child.release();

	char[256] buffer;
	mem::Resource* stack = mem::resource_borrow(STACK, &buffer)!!;
	char[] back = stack.alloc(mem::Side.BACK, 16)!!;
	assert(stack.side_of(back)!! == BACK);
	stack.release();
}
