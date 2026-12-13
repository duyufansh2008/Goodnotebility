import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';
import {chromium,webkit} from 'playwright';
import {PDFDocument,PDFName} from 'pdf-lib';
import {enter,preview} from '../fixtures/accounts.mjs';
import {mathSpans} from '../../src/text/math-syntax.ts';

const fraction=String.raw`\[\frac{123}{456}\]`;
const reply=`分数和根号\n${fraction}\n${String.raw`其中 \(x^2\) 和 $\sqrt{4}$ 都可编辑。`}`;
import {frame} from '../fixtures/chatkit-events.mjs';
const response=frame('delta',reply)+frame('done',null);
assert.deepEqual([...mathSpans(reply+'\n$$y=2$$')].map(({tex,display})=>[tex,display]),[
  [String.raw`\frac{123}{456}`,true],['x^2',false],[String.raw`\sqrt{4}`,false],['y=2',true]
]);
assert.deepEqual([...mathSpans(String.raw`价格 $20 到 $25。未结束：\(x。转义：\$3`)],[]);

const server=process.env.WRITE_URL?undefined:await preview({preview:{host:'127.0.0.1',port:0},plugins:[{
  name:'formula-test-replies',configurePreviewServer(server){
    server.middlewares.use((req,res,next)=>{
      res.setHeader('Content-Security-Policy',"font-src 'self'");
      if(req.url==='/write/api/ask'){
        res.setHeader('Content-Type','text/event-stream');res.end(response);return;
      }
      if(req.url==='/write/api/name'){
        res.setHeader('Content-Type','application/json');res.end(JSON.stringify({board:'公式测试'}));return;
      }
      next();
    });
  }
}]});
const url=process.env.WRITE_URL || `http://127.0.0.1:${server.httpServer.address().port}/write/`;

async function exercise(engine,worker=false){
  const name=worker?'chromium WebGPU worker':engine;
  const browser=await ({chromium,webkit})[engine].launch(worker?{args:['--enable-unsafe-webgpu','--enable-unsafe-swiftshader',
    '--use-angle=swiftshader','--enable-features=Vulkan','--use-vulkan=swiftshader']}:
    engine==='webkit' && process.env.WRITE_WEBKIT?{executablePath:process.env.WRITE_WEBKIT}:{});
  try{
    const page=await browser.newPage({locale:'zh-CN',viewport:{width:900,height:690},deviceScaleFactor:2,
      reducedMotion:'reduce',serviceWorkers:server?'allow':'block'});
    page.setDefaultTimeout(20000);
    const errors=[];
    page.on('pageerror',error=>errors.push(error.message));
    if(process.env.WRITE_SCREENSHOT){
      page.on('requestfailed',request=>console.log(request.url(),request.failure()));
      page.on('response',response=>{if(response.status()>=400)console.log(response.status(),response.url());});
    }
    if(!server){
      await page.route('**/write/api/name',route=>route.fulfill({json:{board:'公式测试'}}));
      await page.route('**/write/api/ask',route=>route.fulfill({contentType:'text/event-stream',body:response}));
    }
    await enter(page,url);
    if(worker)await page.waitForFunction(()=>document.querySelector('.paper').dataset.renderer==='webgpu-worker');
    const button=name=>page.getByRole('button',{name,exact:true});
    const editor=page.getByRole('textbox',{name:'编辑画布文字'});
    const menu=name=>page.getByRole('menuitem',{name,exact:true});
    async function download(name){
      await button('文档').click();
      const event=page.waitForEvent('download');
      await menu(name).click();
      return readFile(await (await event).path());
    }
    // Detect a real fraction rule with ink on both sides of it. Raw LaTeX source does not have one.
    async function fractionVisible(rect){
      try{await page.waitForFunction(({x,y,width,height})=>{
        const surface=document.querySelector('.paper');
        const context=window.paperPixels(surface), k=context.canvas.width/surface.clientWidth;
        const {data}=context.getImageData(Math.round(x*k),Math.round(y*k),Math.round(width*k),Math.round(height*k));
        const columns=Math.round(width*k),rows=Math.round(height*k), runs=[];
        for(let row=0;row<rows;row++){
          let current=0,best=0;
          for(let column=0;column<columns;column++){
            current=data[(row*columns+column)*4+3]>85?current+1:0;
            best=Math.max(current,best);
          }
          runs.push(best);
        }
        return runs.some((run,row)=>run>=22*k && row>=16*k && runs.slice(row-16*k,row-3*k).some(n=>n>=2*k)
          && runs.slice(row+4*k,row+23*k).some(n=>n>=2*k));
      },rect);}catch(error){
        if(process.env.WRITE_SCREENSHOT){
          console.log(name,rect,await page.evaluate(()=>({fonts:document.fonts.size,renderer:document.querySelector('.paper').dataset.renderer})));
          await page.screenshot({path:process.env.WRITE_SCREENSHOT+'-'+engine+'-'+worker+'.png'});
        }
        throw error;
      }
    }

    const pdf=await PDFDocument.create();pdf.addPage([440,360]);
    await page.getByLabel('导入本机文件',{exact:true}).setInputFiles({name:'算式底稿.pdf',mimeType:'application/pdf',buffer:Buffer.from(await pdf.save())});
    await button('添加到当前画板').press('Enter');await button('确认放置').click();
    const paper=await page.getByRole('img',{name:'算式底稿.pdf · 1',exact:true}).boundingBox();
    const point={x:paper.x+40,y:paper.y+40};
    await button('文字').click();await page.mouse.click(point.x,point.y);
    await editor.fill(fraction);await page.keyboard.press('Control+Enter');
    await fractionVisible({...point,width:100,height:65});
    // Edit the original source, preserving both incomplete syntax and ordinary currency.
    await page.mouse.click(point.x+10,point.y+18);
    assert.equal(await editor.inputValue(),fraction);
    const manual=fraction+'\n'+String.raw`价格 $20 到 $25。未完成：\(x`;
    await editor.fill(manual);await page.keyboard.press('Control+Enter');
    const annotated=await PDFDocument.load(await download('导出批注 PDF'));
    assert.equal(annotated.getPage(0).node.Resources().lookup(PDFName.of('XObject')).keys().length,1);

    await button('搜索 · 询问画布助教').click();
    const question=page.getByRole('textbox',{name:'向画布助教提问'});
    await question.fill('请写出分数和根号');await question.press('Enter');
    await page.locator('.answer .katex mfrac').waitFor({state:'attached'});
    await button('加入画板').click();await button('已加入画板').waitFor();
    await button('关闭画布助教').click();
    const selection=page.locator('.block-outline');await selection.waitFor();
    const box=await selection.boundingBox();
    const region={x:Math.max(0,Math.floor(box.x)),y:Math.max(0,Math.floor(box.y)),width:120,height:Math.min(120,box.height)};
    await fractionVisible(region);
    const backup=await download('导出整个画布');
    assert.deepEqual(JSON.parse(backup).strokes.filter(s=>s.tool==='text').map(s=>s.text),[manual,reply]);
    if(server){
      await page.waitForFunction(()=>/\/sw-[\da-f]+\.js$/.test(navigator.serviceWorker.controller?.scriptURL??''));
      await page.context().setOffline(true);
    }
    await page.reload();await page.locator('.paper.ready').waitFor();
    await fractionVisible(region);
    await page.keyboard.press('v');await page.keyboard.press('ArrowLeft');await page.keyboard.press('Enter');
    assert.equal(await editor.inputValue(),reply);
    assert.deepEqual(errors,[]);
    if(worker)assert.equal(await page.locator('.paper').getAttribute('data-renderer'),'webgpu-worker');
    console.log(name,'verified rendered manual and imported fractions, editable source, PDF export, backup and',server?'offline reload':'reload');
  }finally{await browser.close();}
}

try{
  for(const engine of (process.env.WRITE_ENGINES || 'chromium,webkit').split(','))await exercise(engine);
  if(process.env.WRITE_GPU==='1')await exercise('chromium',true);
}finally{await server?.close();}
