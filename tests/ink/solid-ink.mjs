import assert from 'node:assert/strict';
import {chromium,webkit} from 'playwright';
import {PNG} from 'playwright-core/lib/utilsBundle';
import {enter,preview} from '../fixtures/accounts.mjs';

const server=await preview({build:{outDir:process.env.WRITE_BASE_DIST || 'dist'},preview:{host:'127.0.0.1',port:0}});
const url='http://127.0.0.1:'+server.httpServer.address().port+'/write/';
const line=(id,y,color)=>({id,tool:'pencil',size:16,angle:0,color,
  points:[-40,40].map((x,t)=>({x,y,t,p:1,alt:Math.PI/2,az:0,roll:0}))});
const board={format:'miles-write',version:4,
  strokes:[line('old',-11,'#282828'),line('black',9,'#000000'),line('blue',36,'#265ebb')],
  view:{tool:'pencil',camera:{x:-60.1,y:-45.1,zoom:8},angle:35,selectedPdf:'',
    colors:{pencil:'#282828',text:'#282828',marker:'#f1d53c'},sizes:{pencil:16,eraser:24,marker:14,text:20}}};

try{
  for(const name of (process.env.WRITE_ENGINES || 'webkit,chromium').split(',')){
    const browser=await (name==='webkit'?webkit.launch({executablePath:process.env.WRITE_WEBKIT}):
      chromium.launch({args:['--enable-unsafe-webgpu','--enable-unsafe-swiftshader','--use-angle=swiftshader','--enable-features=Vulkan','--use-vulkan=swiftshader']}));
    try{
      const page=await browser.newPage({reducedMotion:'reduce',locale:'zh-CN',viewport:{width:960,height:800},deviceScaleFactor:2,hasTouch:true});
      page.setDefaultTimeout(10000);
      if(process.env.WRITE_NAV_MODE==='previous')await page.addInitScript(()=>
        localStorage.setItem('miles-write-render-settings-v1',JSON.stringify({mode:'previous'})));
      await enter(page,url);
      await page.getByLabel('导入本机文件',{exact:true}).setInputFiles({name:'ink.mileswrite',mimeType:'application/json',buffer:Buffer.from(JSON.stringify(board))});
      await page.getByRole('status').filter({hasText:'已恢复画板 · 3 个对象'}).waitFor();
      await page.evaluate(()=>window.paperSettled());
      await page.waitForFunction(()=>!document.querySelector('.paper').getAnimations().length);
      const renderer=await page.locator('.paper').getAttribute('data-renderer');
      // The sample straddles both axes of the tile grid, including their intersection.
      const shot=PNG.sync.read(await page.screenshot({path:process.env.AUDIT && process.env.AUDIT+'/'+name+'.png'}));
      function deviation(y0,y1,r,g,b){
        let max=0,changed=0;
        for(let y=y0*2;y<y1*2;y++)for(let x=200*2;x<760*2;x++){
          const i=(y*shot.width+x)*4;
          const delta=Math.max(Math.abs(shot.data[i]-r),Math.abs(shot.data[i+1]-g),Math.abs(shot.data[i+2]-b));
          max=Math.max(max,delta);if(delta)changed++;
        }
        return {max,changed};
      }
      const black=deviation(202,504,0,0,0),blue=deviation(610,700,38,94,187);
      const ink=await page.locator('.paper').evaluate(paper=>{
        const ctx=window.paperPixels(paper),k=ctx.canvas.width/paper.clientWidth;
        const rgba=ctx.getImageData(200*k,202*k,560*k,302*k).data;
        let max=0,minAlpha=255;
        for(let i=0;i<rgba.length;i+=4){
          max=Math.max(max,rgba[i],rgba[i+1],rgba[i+2]);minAlpha=Math.min(rgba[i+3],minAlpha);
        }
        return {max,minAlpha,k};
      });
      console.log(name,renderer,{ink,black,blue});
      assert.equal(ink.max,0);
      assert(ink.minAlpha>=254);
      assert(black.max<=(process.env.WRITE_NAV_MODE==='previous'?1:0),'No gray, repeated grain or seams across old and new black strokes');
      assert(blue.max<=1,'Color must stay uniform at maximum zoom');
      await page.getByRole('button',{name:'铅笔',exact:true}).click();
      assert.equal(await page.getByRole('button',{name:'黑色',exact:true}).getAttribute('aria-pressed'),'true');
    }finally{await browser.close();}
  }
}finally{await server.close();}
