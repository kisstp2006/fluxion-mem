// SPDX-License-Identifier: BSL-1.0
using Fluxion.Mem;
using System.Runtime.CompilerServices;
static class Program
{
    enum Category : byte { Level = 10, Frame = 200, Temporary = 3 }
    static int checks;
    static void Require(bool ok) { checks++; if (!ok) throw new Exception($"Mem assertion {checks} failed"); }
    static void Throws<T>(Action action) where T : Exception { try { action(); } catch (T) { checks++; return; } throw new Exception($"Expected {typeof(T).Name}"); }
    static void TestArena()
    {
        using var arena = new Arena(4096);
        var a = arena.Allocator;
        var first = a.Allocate(64, 64); first.Write(1234); Require(arena.Owns(first) && arena.IsLastAllocation(first));
        using (var access = first.Access()) { Require(access.Span.Length == 64); Throws<InvalidOperationException>(() => first.TryResize(128)); }
        Require(first.TryResize(128)); Require(first.Read<int>() == 1234);
        Throws<InvalidOperationException>(arena.Reset);
        first.Dispose(); Require(arena.Used < 64); arena.Reset(); Throws<ObjectDisposedException>(() => first.Read<int>());
        using (var scope = arena.Scope()) { using var block = a.Allocate(400); block.Write(99); Require(block.Read<int>() == 99); }
        Require(arena.Used == 0 && arena.HighWater >= 400);
        Throws<ArgumentOutOfRangeException>(() => a.Allocate(10, 3));
        Require(a.TryAllocate(nuint.MaxValue) is null);
        var loan = a.Allocate(16);
        var borrowed = loan.Access(); loan.Dispose(); borrowed.Span[0] = 99;
        Throws<InvalidOperationException>(arena.Reset); borrowed.Dispose(); arena.Reset();
        Throws<ObjectDisposedException>(() => loan.Read<byte>());
        using var retained = a.Allocate(20); retained.Write(42); arena.Dispose(); Require(retained.Read<int>() == 42); Throws<ObjectDisposedException>(() => a.Allocate(1));
    }
    static void TestStack()
    {
        using var stack = new Stack(4096);
        using (var front = stack.Allocator(Side.Front).Allocate(128))
        using (var back = stack.Allocator(Side.Back).Allocate(128, 64))
        {
            front.Write(12); back.Write(24); Require(front.Read<int>() == 12 && back.Read<int>() == 24);
            Require(stack.SideOf(front) == Side.Front && stack.SideOf(back) == Side.Back);
            Require(!back.TryResize(256)); Require(stack.UsedBy(Side.Front) >= 128 && stack.UsedBy(Side.Back) >= 128);
            Throws<InvalidOperationException>(() => stack.Reset(Side.Front));
        }
        stack.ResetAll(); Require(stack.Remaining == 4096);
        Throws<ArgumentOutOfRangeException>(() => stack.Allocator((Side)2));
    }
    static void TestFreeList()
    {
        using var tiny = new FreeList(4); Require(tiny.Verify() && tiny.Capacity == 0);
        using var list = new FreeList(65536);
        var allocator = list.Allocator;
        var random = new Random(3812); var blocks = new NativeBlock?[64]; var values = new byte[64];
        for (int step = 0; step < 10000; step++)
        {
            int i = random.Next(blocks.Length);
            if (blocks[i] is NativeBlock block)
            {
                using (var access = block.Access()) foreach (byte value in access.Span) Require(value == values[i]);
                if (random.Next(3) != 0) { block.Dispose(); blocks[i] = null; }
                else if (block.TryResize((nuint)random.Next(1, 300))) { using var access = block.Access(); access.Span.Fill(values[i]); }
            }
            else
            {
                blocks[i] = allocator.TryAllocate((nuint)random.Next(1, 300), (nuint)(1 << random.Next(0, 9)));
                if (blocks[i] is NativeBlock allocated) { values[i] = (byte)random.Next(256); using var access = allocated.Access(); access.Span.Fill(values[i]); }
            }
            Require(list.Verify());
        }
        foreach (var block in blocks) block?.Dispose();
        Require(list.Used == 0 && list.FreeBytes == list.Capacity && list.BlockCount == 1);
    }
    static void TestPool()
    {
        using var pool = new Pool<long>(16);
        for (uint i = 0; i < 16; i++) Require(pool.CreateWith(i * 7) == i);
        Require(pool.IsFull && !pool.TryCreate(out _) && pool.Get(10) == 70);
        Require(pool.Values().Sum(p => p.Value) == 840);
        pool.DestroyIndex(3); Throws<ArgumentOutOfRangeException>(() => pool.DestroyIndex(3));
        Require(pool.CreateWith(777) == 3); Require(pool.Get(3) == 777);
        Throws<ArgumentOutOfRangeException>(() => pool.Get(16)); pool.Reset();
        var slot = pool.Rent(); slot.Value = 1234; Require(slot.Value == 1234);
        Throws<InvalidOperationException>(pool.Reset); pool.Dispose(); Require(slot.Value == 1234); slot.Dispose();
        Throws<ObjectDisposedException>(() => { _ = slot.Value; });
    }
    static void TestTracking()
    {
        using var tracking = new Tracking<Category>();
        tracking.SetLimit(Category.Level, 2048);
        var level = tracking.Allocator(Category.Level);
        using (var block = level.Allocate(100))
        {
            Require(tracking.Stats(Category.Level).LiveBytes == 100);
            Require(block.TryResize(200)); Require(tracking.Stats(Category.Level).LiveBytes == 200);
            Require(level.TryAllocate(2000) is null); Require(tracking.Stats(Category.Level).RefusedCount == 1);
            Throws<InvalidOperationException>(tracking.ResetCounters);
            Require(tracking.Report().Contains("Level") && tracking.LeakCount == 1);
        }
        tracking.ResetCounters(); Require(tracking.Totals.IsEmpty && tracking.LimitOf(Category.Level) == 2048);
        var child = new Arena(1024, tracking.Allocator(Category.Frame));
        Require(tracking.Stats(Category.Frame).LiveBytes == 1024);
        Throws<InvalidOperationException>(tracking.ResetCounters);
        child.Dispose(); Require(tracking.Stats(Category.Frame).IsEmpty);
        var retained = new Arena(512, level); tracking.Dispose(); using (var block = retained.Allocator.Allocate(16)) { block.Write(99); Require(block.Read<int>() == 99); } retained.Dispose();
    }
    [MethodImpl(MethodImplOptions.NoInlining)]
    static WeakReference AbandonBlock(Allocator allocator) { var block = allocator.Allocate(123); return new WeakReference(block); }
    [MethodImpl(MethodImplOptions.NoInlining)]
    static void AbandonChild(Allocator allocator) { var child = new Arena(128, allocator); using var block = child.Allocator.Allocate(32); block.Write(123); }
    // A finalizer runs on its own thread natively; in a browser there is
    // none, and finalizers run when control goes back to the page's event
    // loop - so each round awaits a timer as well as the collector.
    static async Task Collect()
    {
        GC.Collect(); GC.WaitForPendingFinalizers(); GC.Collect();
        await Task.Delay(1);
    }
    static async Task TestFinalization()
    {
        using var tracker = new Tracking<Category>();
        var weak = AbandonBlock(tracker.Allocator(Category.Temporary));
        for (int i = 0; i < 5 && (!tracker.Stats(Category.Temporary).IsEmpty || weak.IsAlive); i++) await Collect();
        Require(!weak.IsAlive && tracker.Stats(Category.Temporary).IsEmpty);
        using var list = new FreeList(65536);
        using var nested = new Tracking<Category>(list.Allocator);
        for (int i = 0; i < 100; i++) AbandonChild(nested.Allocator(Category.Level));
        for (int i = 0; i < 5 && !nested.Totals.IsEmpty; i++) await Collect();
        Require(nested.Totals.IsEmpty && list.Verify() && list.Used == 0);
    }
    public static async Task Main()
    {
        Require(Unsafe.SizeOf<Info>() == 12 * IntPtr.Size && Unsafe.SizeOf<Counters>() == 7 * IntPtr.Size);
        Require(Memory.AbiVersion == 1 && Memory.Forward(17, 16) == 32 && Memory.Backward(31, 16) == 16 && Memory.Padding(17, 16) == 15);
        Require(Memory.Size(Memory.Mib(324) + Memory.Kib(400)) == "324.4 MiB");
        Throws<ArgumentOutOfRangeException>(() => Memory.Forward(nuint.MaxValue, 16));
        TestArena(); TestStack(); TestFreeList(); TestPool(); TestTracking(); await TestFinalization();
        Console.WriteLine($"C# Mem: {checks} assertions, allocator stress, SafeHandle lifetimes and finalization passed");
    }
}
