import assert from 'node:assert/strict';
import { chromium, webkit } from 'playwright';
import { preview, enter } from './accounts.mjs';
import { PDFDocument, rgb } from 'pdf-lib';

import {frame} from './chatkit-events.mjs';
let reply;
const server=process.env.WRITE_URL?null:await preview({preview:{host:'127.0.0.1',port:0},plugins:[{
  name:'controlled-assistant-stream',
  configurePreviewServer(vite){vite.middlewares.use('/write/api/ask',(req,res)=>{
    req.resume();req.once('end',()=>{reply=res;res.setHeader('Content-Type','text/event-stream');});
  });}
}]});
const url=process.env.WRITE_URL || 'http://127.0.0.1:'+server.httpServer.address().port+'/write/';
const pdf=await PDFDocument.create(),first=pdf.addPage([640,820]);
first.drawRectangle({x:0,y:0,width:640,height:820,color:rgb(.9,.25,.18)});
pdf.addPage([640,820]).drawRectangle({x:0,y:0,width:640,height:820,color:rgb(0,.7,.3)});
const data=Buffer.from(await pdf.save());
async function exercise(name){
  const browser=await ({chromium,webkit})[name].launch(name==='webkit' && process.env.WRITE_WEBKIT?{executablePath:process.env.WRITE_WEBKIT}:{});
  try{
    const page=await browser.newPage({locale:'zh-CN',viewport:{width:900,height:680},serviceWorkers:'block'});
    const requests=[],errors=[];
    page.on('pageerror',e=>errors.push(e.message));page.setDefaultTimeout(12000);
    await page.route('**/write/api/ask',async r=>{
      requests.push(r.request().postDataJSON());
      assert.equal(r.request().headers().accept,'text/event-stream');
      await r.fulfill({contentType:'text/event-stream',body:frame('thinking',null)+frame('delta','这是一张带手写批注的页面。')+frame('done',null)});
    });
    await enter(page,url);await page.locator('.paper.ready').waitFor();
    await page.locator('input[aria-label="导入本机文件"]').setInputFiles({name:'study.pdf',mimeType:'application/pdf',buffer:data});
    await page.getByRole('button',{name:'添加到当前画板'}).click();
    await page.getByRole('button',{name:'确认放置'}).click();
    await page.waitForFunction(()=>document.querySelector('.document-page')?.naturalWidth>0);
    await page.mouse.move(164,100);await page.mouse.down();await page.mouse.move(264,100,{steps:10});await page.mouse.up();
    await page.getByRole('button',{name:'文字',exact:true}).click();await page.mouse.click(122,160);
    await page.getByRole('textbox',{name:'编辑画布文字'}).fill('What is an LLM?');await page.keyboard.press('Control+Enter');
    await page.getByRole('button',{name:'铅笔',exact:true}).click();await page.keyboard.press('Escape');
    async function knot(x,y){
      await page.mouse.move(x+12,y);await page.mouse.down();
      for(let i=1;i<=50;i++){const a=4*Math.PI*i/50;await page.mouse.move(x+12*Math.cos(a),y+10*Math.sin(a));}
    }
    const cancelX=370,y=275;
    await knot(cancelX,y);
    await page.locator('.hold-label').waitFor();assert.equal(requests.length,0);
    await page.mouse.up();await page.locator('.hold-label').waitFor({state:'hidden'});
    assert.equal(await page.locator('.assistant-frame').count(),0);
    // Re-press the just-drawn mark. No original ink or trigger should be sent.
    await page.mouse.move(cancelX,y);await page.mouse.down();
    await page.locator('.hold-label').waitFor();await page.locator('.assistant-frame').waitFor();
    await page.mouse.up();await page.getByText('这是一张带手写批注的页面。').waitFor();
    assert.equal(requests.length,1);
    const pixels=await page.evaluate(async ({img,x,y})=>{
      const image=new Image();image.src=img;await image.decode();const c=document.createElement('canvas');
      c.width=image.naturalWidth;c.height=image.naturalHeight;const ctx=c.getContext('2d');ctx.drawImage(image,0,0);
      const scale=c.width/innerWidth;
      const dark=(x,y,w,h)=>{
        const {data}=ctx.getImageData(x*scale,y*scale,w*scale,h*scale);let n=0;
        for(let i=0;i<data.length;i+=4)if(Math.max(...data.slice(i,i+3))<125)n++;
        return n;
      };
      return {width:c.width,height:c.height,red:[...ctx.getImageData(300*scale,125*scale,1,1).data],
        line:dark(170,96,75,10),text:dark(115,158,170,42),knot:dark(x-17,y-16,34,32)};
    },{img:requests[0].image,x:cancelX,y});
    assert.equal(pixels.width/pixels.height,900/680);assert.ok(pixels.red[0]>190 && pixels.red[1]<100,JSON.stringify(pixels));
    assert.ok(pixels.line>40 && pixels.text>40);assert.equal(pixels.knot,0);
    await page.getByRole('textbox',{name:'向画布助教提问'}).fill('这一步为什么？');await page.keyboard.press('Enter');
    await page.waitForFunction(()=>document.querySelectorAll('.answer').length===2);
    assert.equal(requests.length,2);assert.equal(requests[1].history.length,2);assert.equal(requests[1].image,requests[0].image);
    await page.keyboard.press('Escape');await page.locator('.assistant-frame').waitFor({state:'hidden'});
    await knot(430,330);await page.locator('.assistant-frame').waitFor();await page.mouse.up();
    await page.getByText('这是一张带手写批注的页面。').waitFor();assert.equal(requests.length,3);
    if(process.env.WRITE_SCREENSHOT)await page.screenshot({path:process.env.WRITE_SCREENSHOT+'-'+name+'.png'});
    await page.getByRole('button',{name:'关闭画布助教'}).click();
    await page.locator('.assistant-frame').waitFor({state:'hidden'});
    await page.setViewportSize({width:375,height:640});

    await page.evaluate(()=>{
      window.firstAssistantFrame=new Promise(resolve=>{
        function check(){
          const close=document.querySelector('.assistant-frame button[aria-label="关闭画布助教"]');
          if(!close){requestAnimationFrame(check);return;}
          resolve(getComputedStyle(close).outlineStyle);
        }
        requestAnimationFrame(check);
      });
    });
    const opener=page.getByRole('button',{name:'询问画布助教'});
    await opener.click();
    await page.getByRole('button',{name:'讲解当前画面'}).waitFor();
    assert.equal(requests.length,3);const rect=await page.locator('.card').boundingBox();assert.ok(rect.x>=0 && rect.x+rect.width<=375);
    const close=page.getByRole('button',{name:'关闭画布助教'});
    assert.equal(await page.evaluate(()=>window.firstAssistantFrame),'none');
    assert.equal(await close.evaluate(button=>getComputedStyle(button).outlineStyle),'none');
    await page.keyboard.press('Tab');
    assert(await page.getByRole('button',{name:'历史对话',exact:true}).evaluate(button=>button.matches(':focus-visible')));
    await page.keyboard.press('Tab');
    assert(await close.evaluate(button=>button.matches(':focus-visible')));
    await page.keyboard.press('Escape');await page.locator('.assistant-frame').waitFor({state:'hidden'});
    assert(await opener.evaluate(button=>document.activeElement===button));
    const png=await page.evaluate(()=>{
      const c=document.createElement('canvas');c.width=240;c.height=180;
      const g=c.getContext('2d');g.fillStyle='#1948dd';g.fillRect(0,0,240,180);return c.toDataURL().split(',')[1];
    });
    await page.locator('input[aria-label="导入本机文件"]').setInputFiles({name:'diagram.png',mimeType:'image/png',buffer:Buffer.from(png,'base64')});
    await page.getByRole('button',{name:'添加到当前画板'}).click();
    await page.getByRole('button',{name:'确认放置'}).click();
    await page.waitForFunction(()=>Array.from(document.querySelectorAll('.document-page')).some(el=>el.alt.startsWith('diagram') && el.naturalWidth));
    const photo=await page.locator('img[alt="diagram.png · 1"]').boundingBox();
    const x=photo.x+30,yPhoto=photo.y+50;
    await page.mouse.move(x,yPhoto);await page.mouse.down();await page.mouse.move(x+68,yPhoto,{steps:8});await page.mouse.up();
    await page.getByRole('button',{name:'询问画布助教'}).click();
    await page.getByRole('button',{name:'讲解当前画面'}).click();await page.getByText('这是一张带手写批注的页面。').waitFor();
    const colors=await page.evaluate(async ({source,x,yPhoto})=>{
      const img=new Image();img.src=source;await img.decode();const c=document.createElement('canvas');c.width=375;c.height=640;
      const g=c.getContext('2d');g.drawImage(img,0,0,375,640);
      return [yPhoto-6,yPhoto].map(y=>Array.from(g.getImageData(x+28,y,1,1).data));
    },{source:requests[3].image,x,yPhoto});
    assert.ok(colors[0][2]>175 && colors[1][2]<140,JSON.stringify(colors));
    await page.keyboard.press('Escape');await page.locator('.assistant-frame').waitFor({state:'hidden'});
    // A Pencil can lay down the knot, then a fingertip can hold it without leaving another stroke.
    await page.evaluate(()=>{
      const paper=document.querySelector('.paper');
      const pen=(kind,x,y)=>paper.dispatchEvent(new PointerEvent(kind,{bubbles:true,pointerId:401,pointerType:'pen',button:0,
        buttons:kind==='pointerup'?0:1,pressure:kind==='pointerup'?0:.78,clientX:x,clientY:y}));
      pen('pointerdown',124,290);
      for(let i=1;i<=44;i++){const a=i*4*Math.PI/44;pen('pointermove',112+12*Math.cos(a),290+10*Math.sin(a));}
      pen('pointerup',124,290);
      paper.dispatchEvent(new PointerEvent('pointerdown',{bubbles:true,pointerId:402,pointerType:'touch',button:0,clientX:112,clientY:290}));
    });
    await page.locator('.hold-label').waitFor();await page.locator('.assistant-frame').waitFor();
    await page.evaluate(()=>window.dispatchEvent(new PointerEvent('pointerup',{pointerId:402,pointerType:'touch'})));
    await page.getByText('这是一张带手写批注的页面。').waitFor();assert.equal(requests.length,5);
    assert.equal(await page.locator('dialog h2, dialog .mark, .claw').count(),0);
    assert.doesNotMatch(await page.locator('.assistant-frame').innerText(),/OpenClaw|gpt-6\.2-sol|totokens/);
    if(server){
      await page.unroute('**/write/api/ask');reply=undefined;
      const input=page.getByRole('textbox',{name:'向画布助教提问'});
      await input.fill(String.raw`请解释 \(x^2\)`);await input.press('Enter');
      await page.getByText('上传中',{exact:true}).waitFor();assert.equal(await input.inputValue(),'');
      for(let i=0;!reply && i<100;i++)await new Promise(r=>setTimeout(r,20));
      assert.ok(reply);reply.write(frame('thinking',null));
      await page.getByText('思考中',{exact:true}).waitFor();
      const prefix=Buffer.from(frame('delta',String.raw`先看 \(\frac{1}{2}\)。`));
      const split=prefix.indexOf(Buffer.from('看'))+1;
      reply.write(prefix.subarray(0,split));reply.write(prefix.subarray(split));
      await page.getByText('回答中',{exact:true}).waitFor();
      await page.locator('.answer .katex mfrac').waitFor({state:'attached'});
      await page.locator('.question .katex msup').waitFor({state:'attached'});
      reply.write(frame('delta',String.raw`再看 $$\sqrt{9}=3$$`));
      await page.locator('.answer .katex-display msqrt').waitFor({state:'attached'});
      // Nothing has closed the response yet. Both formulae are already on screen.
      assert.equal(await page.locator('.answer .katex').count(),2);
      reply.end(frame('done',null));await page.waitForFunction(()=>!document.querySelector('header [role=status]').textContent);
      reply=undefined;await input.fill('再问');await input.press('Enter');
      for(let i=0;!reply && i<100;i++)await new Promise(r=>setTimeout(r,20));
      reply.end(frame('thinking',null)+frame('delta','部分回答'));
      await page.getByRole('alert').waitFor();await page.getByText('部分回答',{exact:true}).waitFor();await page.getByRole('button',{name:'重试'}).waitFor();
    }
    assert.deepEqual(errors,[]);console.log(name,'cancel, re-press, uninterrupted hold, annotated PDF and image, follow-up, streaming and LaTeX passed');
  }finally{await browser.close();}
}
try{for(const n of (process.env.WRITE_ENGINES || 'chromium,webkit').split(','))await exercise(n);}
finally{await server?.close();}
