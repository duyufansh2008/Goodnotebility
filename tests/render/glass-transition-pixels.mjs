import assert from 'node:assert/strict';
import {writeFile} from 'node:fs/promises';
import {chromium} from 'playwright';
import {PNG} from 'playwright-core/lib/utilsBundle';
import {createServer} from 'vite';

const server=await createServer({server:{host:'127.0.0.1',port:0}});
await server.listen();
const browser=await chromium.launch({args:['--enable-unsafe-webgpu','--enable-unsafe-swiftshader',
  '--use-angle=swiftshader','--enable-features=Vulkan','--use-vulkan=swiftshader']});
const width=272,height=192;
try{
  const address='http://127.0.0.1:'+server.httpServer.address().port+'/write/';
  const page=await browser.newPage({viewport:{width:width*2,height},serviceWorkers:'block'});
  await page.route(address+'wave-fixture',r=>r.fulfill({contentType:'text/html',
    body:'<style>body{margin:0;display:flex;background:#b7cfe3}canvas{display:block}</style>'}));
  await page.goto(address+'wave-fixture');
  await page.evaluate(async({width,height})=>{
    const [{WaveRenderer},{openWave},model]=await Promise.all([
      import('/write/src/components/liquid-glass/glass-wave-renderer.ts'),
      import('/write/src/render/webgpu-wave.ts'),
      import('/write/src/components/liquid-glass/glass-wave-model.ts')
    ]);
    const canvas=()=>Object.assign(document.createElement('canvas'),{width,height});
    const glOutput=canvas(),gpuOutput=canvas();
    document.body.append(glOutput,gpuOutput);
    const gl=new WaveRenderer(glOutput,{alpha:true}),gpu=await openWave(gpuOutput,()=>{throw Error('Device lost');});
    const a=canvas(),b=canvas();
    for(const [i,picture] of [a,b].entries()){
      const ctx=picture.getContext('2d');
      const color=ctx.createLinearGradient(0,0,width,height);
      color.addColorStop(0,i?'#e89228':'#143458');color.addColorStop(1,i?'#201e95':'#adeef8');
      ctx.fillStyle=color;ctx.fillRect(0,0,width,height);
      ctx.fillStyle=i?'#81ab4c':'#f2ede4';
      for(let n=0;n<8;n++)ctx.fillRect(10+n*33,14+n*18,23,18);
    }
    const style=model.defaultStyle('center');
    for(const renderer of [gl,gpu]){
      renderer.setScreen(a,width,height,style.blur,'content');
      renderer.setScreen(b,width,height,style.blur,'revealed');
    }
    window.frameWave=progress=>{
      const front=model.waveFront(progress,{x:130,y:90,w:30,h:22},width,height,style);
      const lumps=model.rimLumps(progress,width,height,0,style.rimPulse);
      const dots={data:new Float32Array([40,40,25.8,170,86,20.3]),count:2};
      for(const renderer of [gl,gpu])renderer.render(front,style,lumps,dots,{round:true,release:16});
    };
    window.closeWave=()=>{gl.dispose();gpu.dispose();};
  },{width,height});
  for(const phase of [.12,.34,.52,.74]){
    await page.evaluate(phase=>window.frameWave(phase),phase);
    const shot=await page.screenshot();
    if(process.env.WAVE_DEBUG)await writeFile('/tmp/write-wave-'+phase+'.png',shot);
    const png=PNG.sync.read(shot);
    let total=0,over=0,visible=0;
    for(let y=0;y<height;y++)for(let x=0;x<width;x++)for(let c=0;c<3;c++){
      const a=(y*png.width+x)*4+c;
      const d=Math.abs(png.data[a]-png.data[a+width*4]);
      total+=d;if(d>12)over++;
      if(c===0 && Math.abs(png.data[a]-0xb7)>10)visible++;
    }
    if(phase<.6)assert(visible>width*height*.005,'the reference wave produces visible pixels');
    const n=width*height*3;
    console.log(phase,'mean channel difference',(total/n).toFixed(3),'fraction over 12',(over/n).toFixed(4));
    assert(total/n<1.5 && over/n<.025,'wave color and distortion match at phase '+phase);
  }
  await page.evaluate(()=>window.closeWave());
}finally{await browser.close();await server.close();}
