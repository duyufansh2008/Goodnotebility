import assert from 'node:assert/strict';
import {chromium} from 'playwright';
import {createServer} from 'vite';

const server=await createServer({server:{host:'127.0.0.1',port:0}});
await server.listen();
const url='http://127.0.0.1:'+server.httpServer.address().port+'/write/paper-metrics-fixture';
const browser=await chromium.launch({args:['--enable-unsafe-webgpu','--enable-unsafe-swiftshader',
  '--use-angle=swiftshader','--enable-features=Vulkan','--use-vulkan=swiftshader']});
try {
  const page=await browser.newPage();
  await page.route(url,route=>route.fulfill({contentType:'text/html',body:'<!doctype html><title>Paper metrics</title>'}));
  await page.goto(url);
  const result=await page.evaluate(async()=>{
    localStorage.setItem('miles-write-render-settings-v1',JSON.stringify({mode:'webgpu'}));
    const [{renderPaper},{Scene}]=await Promise.all([
      import('/write/src/render/paper.ts'),import('/write/src/canvas/scene.ts')
    ]);
    const scene=new Scene();
    const point=(x,y)=>({x,y,t:0,p:.5,tx:0,ty:0,roll:0});
    const marker=(id,x,y)=>({id,tool:'marker',angle:0,size:8,color:'#ebd940',points:[point(x,y),point(x+10,y)]});
    scene.set(marker('a',24,24),true);
    const live=marker('live',42,66),canvas=document.createElement('canvas');
    const camera={x:0,y:0,zoom:1};
    const area={x:0,y:0,right:128,bottom:128};
    let complete;
    const renderer=await renderPaper(canvas,()=>{},true,timing=>complete(timing));
    async function submit() {
      let timer;
      try{
        return await new Promise((resolve,reject)=>{
          timer=setTimeout(()=>reject(Error('Paper metrics were not delivered')),5000);
          complete=resolve;
          renderer.draw(scene,camera,1,128,128,undefined,area,live,[],true);
        });
      }finally{clearTimeout(timer);}
    }
    try{
      const initial=await submit();
      const reuse=await submit();
      scene.set(marker('b',34,34),true);
      const updated=await submit();
      const reuseAfterEdit=await submit();
      const base={x:0,y:0,right:680,bottom:512};
      scene.set(marker('c',542,54),true);
      const committed=await new Promise((resolve,reject)=>{
        const timeout=setTimeout(()=>reject(Error('GPU tile composition did not submit')),5000);
        complete=timing=>{clearTimeout(timeout);resolve(timing);};
        renderer.draw(scene,camera,1,680,512,base,base,undefined,[],true);
      });
      const pixels=canvas.getContext('2d').getImageData(0,0,680,512).data;
      const first=pixels[(24*680+29)*4+3],second=pixels[(54*680+547)*4+3];
      const source=scene.tile(0,0,1).canvas.getContext('2d').getImageData(29,24,1,1).data[3];
      // Reuse the worker bitmap at its exact scale. A subsequent erase must
      // invalidate it just like a tile originally painted on this thread.
      const address=scene.warmTiles(camera,1,680,512).find(t=>t.x===0 && t.y===0);
      const other=new Scene();
      const a=scene.get('a');
      other.set(a,true);
      const bitmap=await createImageBitmap(other.tile(0,0,address.scale).canvas);
      scene.cacheBitmap(address,bitmap);
      bitmap.close();
      const warm=scene.tile(0,0,address.scale).canvas.getContext('2d').getImageData(14,12,1,1).data[3];
      scene.set(a,false);
      const erased=scene.tile(0,0,address.scale).canvas.getContext('2d').getImageData(14,12,1,1).data[3];
      return {initial,reuse,updated,reuseAfterEdit,committed,first,second,source,warm,erased};
    }finally{renderer.close();}
  });
  assert(result.warm>0 && !result.erased,'prefetched tiles must respect later deletions');
  assert(result.committed.misses>0 && result.source>0 && Math.abs(result.first-result.source)<=1 && result.second>0,JSON.stringify(result));
  assert(result.initial.uploads>0 && result.initial.misses>0);
  for(const reuse of [result.reuse,result.reuseAfterEdit]){
    assert.equal(reuse.uploads,0,'a submission with an unchanged tile reports no upload');
    assert.equal(reuse.misses,0);
    assert(reuse.hits>0);
  }
  assert(result.updated.uploads>0 && result.updated.uploads<result.initial.uploads,'an edit uploads only the changed pixels');
  assert(result.updated.misses>0,'a stale GPU texture is a cache miss');
  console.log('Per-submission metrics verified across first upload, cache reuse, partial upload and reuse after edit');
}finally{await browser.close();await server.close();}
