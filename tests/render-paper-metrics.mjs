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
    const [{renderPaper},{Scene}]=await Promise.all([
      import('/write/src/render/paper.ts'),import('/write/src/scene.ts')
    ]);
    const scene=new Scene();
    const point=(x,y)=>({x,y,t:0,p:.5,tx:0,ty:0,roll:0});
    const marker=(id,x,y)=>({id,tool:'marker',size:8,color:'#ebd940',points:[point(x,y),point(x+10,y)]});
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
      return {initial,reuse,updated,reuseAfterEdit};
    }finally{renderer.close();}
  });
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
