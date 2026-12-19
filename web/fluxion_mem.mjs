// SPDX-License-Identifier: MIT OR Apache-2.0
export async function loadMem(source, imports = {}) {
    const bytes = source instanceof Uint8Array || source instanceof ArrayBuffer
        ? source : await (await fetch(source)).arrayBuffer();
    let api;
    const view = () => new DataView(api.memory.buffer);
    const wasi = {
        args_sizes_get(argc, size) { view().setUint32(argc, 0, true); view().setUint32(size, 0, true); return 0; },
        args_get() { return 0; },
        random_get(pointer, length) {
            const memory = new Uint8Array(api.memory.buffer);
            for (let offset = 0; offset < length; offset += 65536)
                globalThis.crypto.getRandomValues(memory.subarray(pointer + offset, pointer + Math.min(length, offset + 65536)));
            return 0;
        },
        proc_exit(code) { throw new Error(`Fluxion mem WASM exit: ${code}`); },
    };
    wasi.clock_res_get = (_clock, result) => { view().setBigUint64(result, 1000000n, true); return 0; };
    wasi.clock_time_get = (clock, _precision, result) => {
        const ms = clock === 0 ? Date.now() : performance.now();
        view().setBigUint64(result, BigInt(Math.floor(ms * 1000000)), true); return 0;
    };
    // The libraries need no host files. Unsupported optional WASI operations return ENOSYS.
    const module = await WebAssembly.compile(bytes);
    for (const item of WebAssembly.Module.imports(module))
        if (item.module === 'wasi_snapshot_preview1' && item.kind === 'function' && !(item.name in wasi))
            wasi[item.name] = () => 52;
    const instance = await WebAssembly.instantiate(module, { wasi_snapshot_preview1: wasi, ...imports });
    api = instance.exports;
    api._initialize?.();
    return {
        exports: api,
        allocate(length) {
            if (!Number.isInteger(length) || length < 0 || length > 0x7fffffff) throw new RangeError('Invalid allocation size');
            const pointer = api.fx_mem_web_alloc(length);
            if (!pointer) throw new RangeError('WASM allocation failed');
            return pointer;
        },
        free(pointer) { api.fx_mem_web_free(pointer); },
        memory() { return new Uint8Array(api.memory.buffer); },
    };
}
