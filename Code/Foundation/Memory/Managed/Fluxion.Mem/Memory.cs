// SPDX-License-Identifier: MIT OR Apache-2.0
using System.Runtime.InteropServices;
using Microsoft.Win32.SafeHandles;
using System.Runtime.CompilerServices;
using System.Reflection;
using System.Diagnostics.CodeAnalysis;
using System.Text;
namespace Fluxion.Mem;

public enum Side : uint { Front, Back }
[StructLayout(LayoutKind.Sequential)]
public struct Counters
{
    public nuint LiveBytes, LiveCount, PeakBytes, TotalBytes, TotalCount, RefusedCount, Limit;
    public readonly bool IsEmpty => LiveBytes == 0 && LiveCount == 0;
}
[StructLayout(LayoutKind.Sequential)]
public struct Info
{
    public nuint Capacity, Used, HighWater, Remaining, FrontUsed, BackUsed, FrontHighWater, BackHighWater, Live, LargestFree, BlockCount, Bytes;
}
// Also serializes SafeHandle finalization with native allocator mutation.
internal static class NativeGate { internal static readonly object Sync = new(); }
internal sealed class ResourceHandle : SafeHandleZeroOrMinusOneIsInvalid
{
    internal int ActiveLeases;
    internal bool Disposed;
    internal ResourceLease? Parent;
    internal ResourceHandle(nint value, ResourceLease? parent) : base(true) { SetHandle(value); Parent = parent; }
    protected override bool ReleaseHandle()
    {
        lock (NativeGate.Sync) { Native.fx_mem_resource_release(handle); Parent?.Dispose(); Parent = null; return true; }
    }
}
// Persistent leases are owned by finalizable SafeHandles; temporary ones use using.
internal sealed class ResourceLease : IDisposable
{
    private ResourceHandle? owner;
    private readonly bool persistent;
    internal nint Pointer { get; }
    internal ResourceLease(ResourceHandle value, bool persistent = false)
    {
        ObjectDisposedException.ThrowIf(value.Disposed, typeof(Resource));
        this.persistent = persistent;
        bool added = false;
        value.DangerousAddRef(ref added);
        owner = value; Pointer = value.DangerousGetHandle();
        if (persistent) value.ActiveLeases++;
    }
    public void Dispose()
    {
        lock (NativeGate.Sync) { var value = owner; if (value is null) return; owner = null; if (persistent) value.ActiveLeases--; value.DangerousRelease(); }
    }
}
internal sealed class AllocationHandle : SafeHandleZeroOrMinusOneIsInvalid
{
    internal readonly ResourceLease Owner;
    internal readonly nuint Tag, Alignment;
    internal nuint Length;
    internal readonly uint? PoolIndex;
    internal int Accesses;
    internal bool Disposed;
    internal AllocationHandle(nint pointer, nuint length, nuint alignment, nuint tag, ResourceLease owner, uint? poolIndex = null) : base(true)
    { SetHandle(pointer); Length = length; Alignment = alignment; Tag = tag; Owner = owner; PoolIndex = poolIndex; }
    internal void Remapped(nint pointer, nuint length) { SetHandle(pointer); Length = length; }
    protected override bool ReleaseHandle()
    {
        lock (NativeGate.Sync)
        {
            if (PoolIndex is uint index) Native.fx_mem_resource_pool_destroy(Owner.Pointer, index);
            else Native.fx_mem_resource_free(Owner.Pointer, Tag, handle, Length, Alignment);
            Owner.Dispose(); return true;
        }
    }
}
internal sealed class AccessLease : SafeHandleZeroOrMinusOneIsInvalid
{
    private readonly AllocationHandle owner;
    internal readonly nint Pointer;
    internal readonly int Length;
    internal AccessLease(AllocationHandle value) : base(true)
    {
        ObjectDisposedException.ThrowIf(value.Disposed, typeof(NativeBlock));
        if (value.Length > int.MaxValue) throw new InvalidOperationException("Use smaller native blocks for span access.");
        bool added = false; value.DangerousAddRef(ref added);
        owner = value; Pointer = value.DangerousGetHandle(); Length = (int)value.Length; value.Accesses++; SetHandle(1);
    }
    protected override bool ReleaseHandle() { lock (NativeGate.Sync) { owner.Accesses--; owner.DangerousRelease(); return true; } }
}
// Use with using; spans obtained here remain valid until this access is disposed.
public readonly ref struct MemoryAccess
{
    private readonly AccessLease lease;
    internal MemoryAccess(AccessLease value) { lease = value; }
    public unsafe Span<byte> Span
    {
        get { ObjectDisposedException.ThrowIf(lease.IsClosed, typeof(MemoryAccess)); return new Span<byte>((void*)lease.Pointer, lease.Length); }
    }
    public void Dispose() => lease.Dispose();
}
public sealed class NativeBlock : IDisposable
{
    internal readonly AllocationHandle Handle;
    internal NativeBlock(AllocationHandle handle) { Handle = handle; }
    public nuint Length { get { lock (NativeGate.Sync) { ObjectDisposedException.ThrowIf(Handle.Disposed, this); return Handle.Length; } } }
    public MemoryAccess Access() { lock (NativeGate.Sync) { return new MemoryAccess(new AccessLease(Handle)); } }
    public unsafe T Read<T>(nuint byteOffset = 0) where T : unmanaged
    {
        using var access = Access();
        if (byteOffset > (nuint)access.Span.Length || (nuint)sizeof(T) > (nuint)access.Span.Length - byteOffset) throw new ArgumentOutOfRangeException(nameof(byteOffset));
        return Unsafe.ReadUnaligned<T>(ref access.Span[(int)byteOffset]);
    }
    public unsafe void Write<T>(T value, nuint byteOffset = 0) where T : unmanaged
    {
        using var access = Access();
        if (byteOffset > (nuint)access.Span.Length || (nuint)sizeof(T) > (nuint)access.Span.Length - byteOffset) throw new ArgumentOutOfRangeException(nameof(byteOffset));
        Unsafe.WriteUnaligned(ref access.Span[(int)byteOffset], value);
    }
    public bool TryResize(nuint bytes, bool allowRemap = true)
    {
        lock (NativeGate.Sync)
        {
            ObjectDisposedException.ThrowIf(Handle.Disposed, this);
            if (Handle.PoolIndex.HasValue) throw new InvalidOperationException("A pool slot has a fixed size.");
            if (Handle.Accesses != 0) throw new InvalidOperationException("Dispose active span accesses before resizing.");
            nint pointer = Handle.DangerousGetHandle();
            nint result = allowRemap ? Native.fx_mem_resource_remap(Handle.Owner.Pointer, Handle.Tag, pointer, Handle.Length, Handle.Alignment, bytes)
                : Native.fx_mem_resource_resize(Handle.Owner.Pointer, Handle.Tag, pointer, Handle.Length, Handle.Alignment, bytes) != 0 ? pointer : 0;
            if (result == 0) return false;
            Handle.Remapped(result, bytes); return true;
        }
    }
    public void Dispose() { lock (NativeGate.Sync) { Handle.Disposed = true; Handle.Dispose(); } }
}
public sealed class Allocator
{
    internal readonly ResourceHandle Handle;
    internal readonly nuint Tag;
    internal Allocator(ResourceHandle handle, nuint tag) { Handle = handle; Tag = tag; }
    public NativeBlock Allocate(nuint bytes, nuint alignment = 16) => TryAllocate(bytes, alignment) ?? throw new OutOfMemoryException();
    public unsafe NativeBlock Allocate<T>(nuint count) where T : unmanaged => Allocate(checked(count * (nuint)sizeof(T)));
    public NativeBlock? TryAllocate(nuint bytes, nuint alignment = 16)
    {
        Memory.ValidateAlignment(alignment);
        lock (NativeGate.Sync)
        {
            var lease = new ResourceLease(Handle, true);
            nint pointer = 0;
            AllocationHandle? allocation = null;
            try
            {
                pointer = Native.fx_mem_resource_alloc(lease.Pointer, Tag, bytes, alignment);
                if (pointer == 0) { lease.Dispose(); return null; }
                allocation = new AllocationHandle(pointer, bytes, alignment, Tag, lease);
                return new NativeBlock(allocation);
            }
            catch
            {
                if (allocation is not null) allocation.Dispose();
                else { if (pointer != 0) Native.fx_mem_resource_free(lease.Pointer, Tag, pointer, bytes, alignment); lease.Dispose(); }
                throw;
            }
        }
    }
}
public abstract class Resource : IDisposable
{
    internal readonly ResourceHandle Handle;
    private protected Resource(uint kind, nuint capacity, Allocator? parent = null, nuint valueSize = 0, nuint alignment = 1)
    {
        lock (NativeGate.Sync)
        {
            ResourceLease? lease = parent is null ? null : new ResourceLease(parent.Handle, true);
            nint value = 0;
            try
            {
                value = Native.fx_mem_resource_create(kind, capacity, valueSize, alignment, lease?.Pointer ?? 0, parent?.Tag ?? 0);
                if (value == 0) throw new OutOfMemoryException();
                Handle = new ResourceHandle(value, lease);
            }
            catch { if (value != 0) Native.fx_mem_resource_release(value); lease?.Dispose(); throw; }
        }
    }
    internal ResourceLease Use() => new(Handle);
    internal void CanReclaim()
    {
        ObjectDisposedException.ThrowIf(Handle.Disposed, this);
        if (Handle.ActiveLeases != 0) throw new InvalidOperationException("Dispose outstanding blocks and child allocators before reclaiming memory.");
    }
    public unsafe Info Info { get { lock (NativeGate.Sync) { using var use = Use(); Info value; Native.fx_mem_resource_info(&value, use.Pointer); return value; } } }
    internal static nint BlockPointer(NativeBlock block)
    {
        ObjectDisposedException.ThrowIf(block.Handle.Disposed, block);
        return block.Handle.DangerousGetHandle();
    }
    public bool Owns(NativeBlock block) { lock (NativeGate.Sync) { using var use = Use(); return Native.fx_mem_resource_owns(use.Pointer, BlockPointer(block), block.Handle.Length) != 0; } }
    public nuint Capacity => Info.Capacity;
    public nuint Used => Info.Used;
    public nuint HighWater => Info.HighWater;
    public nuint Remaining => Info.Remaining;
    internal void ResetCore(nuint tag)
    {
        lock (NativeGate.Sync) { CanReclaim(); using var use = Use(); if (Native.fx_mem_resource_reset(use.Pointer, tag) == 0) throw new InvalidOperationException("Live tracking counters cannot be reset."); }
    }
    internal nuint MarkCore(nuint tag) { lock (NativeGate.Sync) { using var use = Use(); return Native.fx_mem_resource_mark(use.Pointer, tag); } }
    internal void RestoreCore(nuint tag, nuint mark) { lock (NativeGate.Sync) { CanReclaim(); using var use = Use(); if (Native.fx_mem_resource_restore(use.Pointer, tag, mark) == 0) throw new InvalidOperationException(); } }
    public void Dispose() { lock (NativeGate.Sync) { Handle.Disposed = true; Handle.Dispose(); } }
}
public sealed class Arena : Resource
{
    public Arena(nuint bytes, Allocator? parent = null) : base(0, bytes, parent) { }
    public Allocator Allocator => new(Handle, 0);
    public void Reset() => ResetCore(0);
    public nuint Mark() => MarkCore(0);
    public void Restore(nuint mark) => RestoreCore(0, mark);
    public MemoryScope Scope() => new(this, 0);
    public bool IsLastAllocation(NativeBlock block) { lock (NativeGate.Sync) { using var use = Use(); return Native.fx_mem_resource_is_last(use.Pointer, BlockPointer(block), block.Handle.Length) != 0; } }
}
public sealed class Stack : Resource
{
    public Stack(nuint bytes, Allocator? parent = null) : base(1, bytes, parent) { }
    internal static nuint CheckedSide(Side side) => (uint)side < 2 ? (nuint)side : throw new ArgumentOutOfRangeException(nameof(side));
    public Allocator Allocator(Side side) => new(Handle, CheckedSide(side));
    public nuint UsedBy(Side side) => CheckedSide(side) == 0 ? Info.FrontUsed : Info.BackUsed;
    public nuint HighWaterBy(Side side) => CheckedSide(side) == 0 ? Info.FrontHighWater : Info.BackHighWater;
    public void Reset(Side side) => ResetCore(CheckedSide(side));
    public void ResetAll() { Reset(Side.Front); Reset(Side.Back); }
    public nuint Mark(Side side) => MarkCore(CheckedSide(side));
    public void Restore(Side side, nuint mark) => RestoreCore(CheckedSide(side), mark);
    public MemoryScope Scope(Side side) => new(this, CheckedSide(side));
    public Side? SideOf(NativeBlock block) { lock (NativeGate.Sync) { using var use = Use(); int side = Native.fx_mem_resource_side_of(use.Pointer, BlockPointer(block), block.Handle.Length); return side < 0 ? null : (Side)side; } }
}
public sealed class FreeList : Resource
{
    public FreeList(nuint bytes, Allocator? parent = null) : base(2, bytes, parent) { }
    public Allocator Allocator => new(Handle, 0);
    public nuint FreeBytes => Info.Remaining;
    public nuint LargestFree => Info.LargestFree;
    public nuint BlockCount => Info.BlockCount;
    public bool Verify() { lock (NativeGate.Sync) { using var use = Use(); return Native.fx_mem_resource_verify(use.Pointer) != 0; } }
    public void Reset() => ResetCore(0);
    public override string ToString() { var i = Info; return $"{Memory.Size(i.Used)} of {Memory.Size(i.Capacity)} used, {i.BlockCount} free blocks, largest {Memory.Size(i.LargestFree)}"; }
}
public sealed class MemoryScope : IDisposable
{
    private Resource? owner;
    private readonly nuint tag, mark;
    internal MemoryScope(Resource owner, nuint tag) { this.owner = owner; this.tag = tag; mark = owner.MarkCore(tag); }
    public void Dispose() { if (owner is null) return; owner.RestoreCore(tag, mark); owner = null; }
}
public sealed class PoolSlot<T> : IDisposable where T : unmanaged
{
    private readonly NativeBlock block;
    public uint Index { get; }
    internal PoolSlot(NativeBlock block, uint index) { this.block = block; Index = index; }
    public T Value { get => block.Read<T>(); set => block.Write(value); }
    public MemoryAccess Access() => block.Access();
    public void Dispose() => block.Dispose();
}
public sealed class Pool<T> : Resource where T : unmanaged
{
    public const uint None = uint.MaxValue;
    public const uint MaxCapacity = uint.MaxValue - 1;
    private static uint Count(uint count) => count <= MaxCapacity ? count : throw new ArgumentOutOfRangeException(nameof(count));
    public unsafe Pool(uint count, Allocator? parent = null) : base(3, Count(count), parent, (nuint)sizeof(T), 16) { }
    public nuint Live => Info.Live;
    public nuint Available => Info.Remaining;
    public nuint Bytes => Info.Bytes;
    public bool IsEmpty => Live == 0;
    public bool IsFull => Available == 0;
    public void Reset() => ResetCore(0);
    public bool TryCreate(out uint index) { lock (NativeGate.Sync) { using var use = Use(); index = Native.fx_mem_resource_pool_create(use.Pointer); return index != None; } }
    public uint CreateWith(T value) { lock (NativeGate.Sync) { if (!TryCreate(out uint index)) throw new OutOfMemoryException(); Set(index, value); return index; } }
    public unsafe PoolSlot<T>? TryRent()
    {
        lock (NativeGate.Sync)
        {
            var lease = new ResourceLease(Handle, true);
            uint index = None;
            AllocationHandle? allocation = null;
            try
            {
                index = Native.fx_mem_resource_pool_create(lease.Pointer);
                if (index == None) { lease.Dispose(); return null; }
                var pointer = Native.fx_mem_resource_pool_at(lease.Pointer, index);
                allocation = new AllocationHandle(pointer, (nuint)sizeof(T), 16, 0, lease, index);
                return new PoolSlot<T>(new NativeBlock(allocation), index);
            }
            catch
            {
                if (allocation is not null) allocation.Dispose();
                else { if (index != None) Native.fx_mem_resource_pool_destroy(lease.Pointer, index); lease.Dispose(); }
                throw;
            }
        }
    }
    public PoolSlot<T> Rent() => TryRent() ?? throw new OutOfMemoryException();
    private nint LivePointer(ResourceLease use, uint index)
    {
        if (Native.fx_mem_resource_pool_is_live(use.Pointer, index) == 0) throw new ArgumentOutOfRangeException(nameof(index), "The slot is out of range or not live.");
        return Native.fx_mem_resource_pool_at(use.Pointer, index);
    }
    public unsafe T Get(uint index) { lock (NativeGate.Sync) { using var use = Use(); return Unsafe.ReadUnaligned<T>((void*)LivePointer(use, index)); } }
    public unsafe void Set(uint index, T value) { lock (NativeGate.Sync) { using var use = Use(); Unsafe.WriteUnaligned((void*)LivePointer(use, index), value); } }
    public void DestroyIndex(uint index) { lock (NativeGate.Sync) { CanReclaim(); using var use = Use(); if (Native.fx_mem_resource_pool_destroy(use.Pointer, index) == 0) throw new ArgumentOutOfRangeException(nameof(index)); } }
    public bool IsLive(uint index) { lock (NativeGate.Sync) { using var use = Use(); return Native.fx_mem_resource_pool_is_live(use.Pointer, index) != 0; } }
    public IEnumerable<KeyValuePair<uint, T>> Values()
    {
        uint cursor = 0;
        while (TryNext(ref cursor, out var value)) yield return value;
    }
    private unsafe bool TryNext(ref uint cursor, out KeyValuePair<uint, T> value)
    {
        lock (NativeGate.Sync)
        {
            using var use = Use();
            fixed (uint* pointer = &cursor)
            {
                uint index = Native.fx_mem_resource_pool_next(use.Pointer, pointer);
                if (index == None) { value = default; return false; }
                value = new(index, Unsafe.ReadUnaligned<T>((void*)Native.fx_mem_resource_pool_at(use.Pointer, index))); return true;
            }
        }
    }
}
public sealed class Tracking<[DynamicallyAccessedMembers(DynamicallyAccessedMemberTypes.PublicFields)] TTag> : Resource where TTag : struct, Enum
{
    private static readonly TTag[] tags = typeof(TTag).GetFields(BindingFlags.Public | BindingFlags.Static).Select(f => (TTag)f.GetValue(null)!).Distinct().ToArray();
    private static readonly Dictionary<TTag, nuint> indices = tags.Select((value, index) => (value, index)).ToDictionary(p => p.value, p => (nuint)p.index);
    private static readonly string[] names = tags.Select(tag => tag.ToString()).ToArray();
    public static IReadOnlyList<TTag> Tags { get; } = Array.AsReadOnly(tags);
    public Tracking(Allocator? parent = null) : base(4, (nuint)tags.Length, parent) { }
    private static nuint Index(TTag tag) => indices.TryGetValue(tag, out nuint index) ? index : throw new ArgumentOutOfRangeException(nameof(tag));
    public Allocator Allocator(TTag tag) => new(Handle, Index(tag));
    public void SetLimit(TTag tag, nuint bytes) { lock (NativeGate.Sync) { using var use = Use(); if (Native.fx_mem_resource_set_limit(use.Pointer, Index(tag), bytes) == 0) throw new ArgumentOutOfRangeException(nameof(tag)); } }
    public nuint LimitOf(TTag tag) => Stats(tag).Limit;
    public unsafe Counters Stats(TTag tag) { lock (NativeGate.Sync) { using var use = Use(); Counters value; if (Native.fx_mem_resource_stats(&value, use.Pointer, Index(tag)) == 0) throw new ArgumentOutOfRangeException(nameof(tag)); return value; } }
    public unsafe Counters Totals { get { lock (NativeGate.Sync) { using var use = Use(); Counters value; Native.fx_mem_resource_totals(&value, use.Pointer); return value; } } }
    public nuint LeakCount { get { lock (NativeGate.Sync) { using var use = Use(); return Native.fx_mem_resource_leak_count(use.Pointer); } } }
    public bool Leaked => LeakCount != 0;
    public void ResetCounters() => ResetCore(0);
    public unsafe string Report()
    {
        lock (NativeGate.Sync)
        {
            using var use = Use();
            var handles = new GCHandle[names.Length]; var pointers = new nint[names.Length];
            try
            {
                for (int i = 0; i < names.Length; i++) { handles[i] = GCHandle.Alloc(Encoding.UTF8.GetBytes(names[i] + "\0"), GCHandleType.Pinned); pointers[i] = handles[i].AddrOfPinnedObject(); }
                fixed (nint* ptr = pointers)
                {
                    nuint count = Native.fx_mem_resource_report(null, 0, use.Pointer, (byte**)ptr);
                    if (count >= int.MaxValue) throw new OutOfMemoryException();
                    byte[] output = new byte[(int)count + 1];
                    fixed (byte* destination = output) Native.fx_mem_resource_report(destination, (nuint)output.Length, use.Pointer, (byte**)ptr);
                    return Encoding.UTF8.GetString(output, 0, (int)count);
                }
            }
            finally { foreach (var handle in handles) if (handle.IsAllocated) handle.Free(); }
        }
    }
}
public static class Memory
{
    public static uint AbiVersion => Native.fx_mem_abi_version();
    internal static void ValidateAlignment(nuint alignment) { if (Native.fx_mem_valid_alignment(alignment) == 0) throw new ArgumentOutOfRangeException(nameof(alignment)); }
    public static unsafe nuint Forward(nuint value, nuint alignment) { nuint result; if (Native.fx_mem_forward(&result, value, alignment) == 0) throw new ArgumentOutOfRangeException(nameof(value)); return result; }
    public static nuint Backward(nuint value, nuint alignment) { ValidateAlignment(alignment); return Native.fx_mem_backward(value, alignment); }
    public static unsafe nuint Padding(nuint value, nuint alignment) { nuint result; if (Native.fx_mem_padding(&result, value, alignment) == 0) throw new ArgumentOutOfRangeException(nameof(value)); return result; }
    public static bool IsAligned(nuint value, nuint alignment) => Native.fx_mem_is_aligned(value, alignment) != 0;
    public static nuint Stricter(nuint a, nuint b) { nuint value = Native.fx_mem_stricter(a, b); if (value == 0) throw new ArgumentOutOfRangeException(nameof(a)); return value; }
    public static unsafe string Size(nuint bytes) { byte* buffer = stackalloc byte[96]; nuint n = Native.fx_mem_format_size(buffer, 96, bytes); return Encoding.UTF8.GetString(buffer, checked((int)n)); }
    public static nuint Kib(nuint n) => n << 10;
    public static nuint Mib(nuint n) => n << 20;
    public static nuint Gib(nuint n) => n << 30;
}
