// SPDX-License-Identifier: MIT OR Apache-2.0
import {loadMem} from '../../../web/fluxion_mem.mjs';
export async function testMemWasm(bytes){
 const lib=await loadMem(bytes),c=lib.exports;let checks=0;
 const require=x=>{checks++;if(!x)throw new Error('Mem WASM assertion '+checks);};
 const p=lib.allocate(256),view=()=>new DataView(c.memory.buffer);
 require(c.fx_mem_abi_version()===1);view().setUint32(p,99,true);require(c.fx_mem_forward(p,0xffffffff,16)===0&&view().getUint32(p,true)===99);
 const arena=c.fx_mem_resource_create(0,4096,0,1,0,0);require(arena!==0);let a=c.fx_mem_resource_alloc(arena,0,100,64);require(a!==0&&a%64===0);require(c.fx_mem_resource_resize(arena,0,a,100,64,200)===1);require(c.fx_mem_resource_free(arena,0,a,200,64)===1);require(c.fx_mem_resource_reset(arena,0)===1);c.fx_mem_resource_info(p,arena);require(view().getUint32(p+4,true)===0);c.fx_mem_resource_release(arena);
 const list=c.fx_mem_resource_create(2,65536,0,1,0,0);require(list!==0);let seed=123456789;const random=()=>{seed^=seed<<13;seed^=seed>>>17;seed^=seed<<5;return seed>>>0;};const blocks=Array(64).fill(null);
 for(let step=0;step<10000;step++){let i=random()%blocks.length,b=blocks[i];if(b){const memory=new Uint8Array(c.memory.buffer,b.p,b.n);require(memory.every(x=>x===b.value));require(c.fx_mem_resource_free(list,0,b.p,b.n,b.alignment)===1);blocks[i]=null;}else{let n=random()%500+1,alignment=1<<(random()%9),pointer=c.fx_mem_resource_alloc(list,0,n,alignment);if(pointer){let value=random()%256;new Uint8Array(c.memory.buffer,pointer,n).fill(value);blocks[i]={p:pointer,n,alignment,value};}}require(c.fx_mem_resource_verify(list)===1);}
 for(const b of blocks)if(b)require(c.fx_mem_resource_free(list,0,b.p,b.n,b.alignment)===1);require(c.fx_mem_resource_verify(list)===1);c.fx_mem_resource_release(list);
 const pool=c.fx_mem_resource_create(3,8,12,4,0,0);require(pool!==0);for(let i=0;i<8;i++)require(c.fx_mem_resource_pool_create(pool)===i);require(c.fx_mem_resource_pool_create(pool)===-1);require(c.fx_mem_resource_pool_destroy(pool,3)===1);require(c.fx_mem_resource_pool_destroy(pool,3)===0);require(c.fx_mem_resource_pool_create(pool)===3);c.fx_mem_resource_release(pool);
 const tracking=c.fx_mem_resource_create(4,2,0,1,0,0);require(c.fx_mem_resource_set_limit(tracking,0,1024)===1);const child=c.fx_mem_resource_create(0,512,0,1,tracking,0);require(child!==0);require(c.fx_mem_resource_stats(p,tracking,0)===1&&view().getUint32(p,true)===512);c.fx_mem_resource_release(tracking);a=c.fx_mem_resource_alloc(child,0,32,16);require(a!==0);require(c.fx_mem_resource_free(child,0,a,32,16)===1);c.fx_mem_resource_release(child);lib.free(p);
 console.log(`Standalone Mem WASM: ${checks} checks, allocator stress and parent lifetimes passed`);
}
if(typeof process!=='undefined'&&process.argv[1]?.endsWith('web.mjs')){const{readFile}=await import('node:fs/promises');await testMemWasm(await readFile(process.argv[2]));}
