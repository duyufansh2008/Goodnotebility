import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';
import {chromium,webkit} from 'playwright';
import {enter,preview} from '../fixtures/accounts.mjs';

const server=await preview({preview:{host:'127.0.0.1',port:0}});
const url='http://127.0.0.1:'+server.httpServer.address().port+'/write/';
const center=rect=>({x:rect.x+rect.width/2,y:rect.y+rect.height/2});
const near=(a,b,pad=.05)=>assert(Math.abs(a-b)<pad,JSON.stringify({a,b,pad}));

async function exercise(name){
  const browser=await ({chromium,webkit})[name].launch(name==='webkit' && process.env.WRITE_WEBKIT?{executablePath:process.env.WRITE_WEBKIT}:{});
  try{
    const page=await browser.newPage({locale:'zh-CN',viewport:{width:900,height:700},serviceWorkers:'block'});
    const errors=[];
    page.on('pageerror',error=>errors.push(error.message));
    await page.route('**/write/api/name',r=>r.fulfill({json:{board:'形状测试',file:''}}));
    await enter(page,url);
    await page.locator('.paper.ready').waitFor();
    const button=name=>page.getByRole('button',{name,exact:true});
    const move=page.getByRole('button',{name:/拖动移动所选块/});
    const rotate=page.getByRole('button',{name:/拖动旋转所选块/});
    const outline=page.locator('.block-outline');
    const saved=async kind=>{
      await page.waitForFunction(()=>document.querySelector('.saved')?.textContent==='已存本机');
      return page.evaluate(kind=>new Promise((resolve,reject)=>{
        const req=indexedDB.open(window.personalDatabase());
        req.onerror=()=>reject(req.error);
        req.onsuccess=()=>{
          const db=req.result,all=db.transaction('strokes').objectStore('strokes').getAll();
          all.onerror=()=>reject(all.error);
          all.onsuccess=()=>{resolve(all.result.find(s=>s.tool===kind || s.kind===kind));db.close();};
        };
      }),kind);
    };
    const pointer=async (from,to,finish=true)=>{
      await page.mouse.move(from.x,from.y);await page.mouse.down();
      await page.mouse.move(to.x,to.y,{steps:6});
      if(finish)await page.mouse.up();
    };
    await button('文字').click();
    await page.mouse.click(140,210);
    const input=page.getByRole('textbox',{name:'编辑画布文字'});
    await input.fill('可移动的采购笔记');
    await input.press('Control+Enter');
    await button('选择对象').click();
    await page.mouse.click(167,221);
    await move.waitFor();
    const note=await saved('text'),from=center(await outline.boundingBox());
    await pointer(from,{x:from.x+126,y:from.y+92},false);
    const preview=center(await outline.boundingBox());
    near(preview.x,from.x+126,1);near(preview.y,from.y+92,1);
    assert.equal((await saved('text')).x,note.x);
    await page.mouse.up();
    const moved=await saved('text');near(moved.x,note.x+126);near(moved.y,note.y+92);
    const pivot=center(await outline.boundingBox()),handle=center(await rotate.boundingBox());
    await pointer(handle,{x:pivot.x+pivot.y-handle.y,y:pivot.y+handle.x-pivot.x});
    const turned=await saved('text');near(turned.rotation,Math.PI/2);
    const nextCenter=center(await outline.boundingBox());near(nextCenter.x,pivot.x,1);near(nextCenter.y,pivot.y,1);
    await button('放大所选块').click();assert((await saved('text')).size>turned.size);
    await button('缩小所选块').click();near((await saved('text')).size,turned.size);
    await button('编辑文字块').click();
    assert(await input.evaluate(el=>el.parentElement.style.transform.includes('rotate(')));
    await input.fill('调整后的笔记');await input.press('Control+Enter');
    near((await saved('text')).rotation,turned.rotation);

    const png=await page.evaluate(()=>{
      const c=document.createElement('canvas');c.width=224;c.height=112;
      const g=c.getContext('2d');g.fillStyle='#2877a9';g.fillRect(0,0,c.width,c.height);
      return c.toDataURL().split(',')[1];
    });
    await page.getByLabel('导入本机文件',{exact:true}).setInputFiles({name:'项目图片.png',mimeType:'image/png',buffer:Buffer.from(png,'base64')});
    await button('添加到当前画板').click();await button('确认放置').click();
    const image=page.locator('img[alt="项目图片.png · 1"]');
    await image.waitFor();
    const location=center(await image.boundingBox());
    await page.mouse.click(location.x,location.y);
    await page.getByRole('group',{name:'图片操作'}).waitFor();
    const initial=await saved('image'),start=center(await outline.boundingBox());
    await pointer(start,{x:start.x-90,y:start.y+76});
    const shifted=await saved('image');near(shifted.x,initial.x-90);near(shifted.y,initial.y+76);
    await button('撤销').click();near((await saved('image')).x,initial.x);
    await button('重做').click();near((await saved('image')).x,shifted.x);
    await button('放大所选块').click();near((await saved('image')).pages[0].width,initial.pages[0].width*1.2);
    await button('缩小所选块').click();near((await saved('image')).pages[0].height,initial.pages[0].height);
    const imagePivot=center(await outline.boundingBox()),imageHandle=center(await rotate.boundingBox());
    await pointer(imageHandle,{x:imagePivot.x+imagePivot.y-imageHandle.y,y:imagePivot.y+imageHandle.x-imagePivot.x});
    const rotated=await saved('image');near(rotated.rotation,Math.PI/2);
    const imageBox=await image.boundingBox();
    near(imageBox.width,rotated.pages[0].height,1);near(imageBox.height,rotated.pages[0].width,1);
    const grab=center(await outline.boundingBox());
    await pointer(grab,{x:grab.x-36,y:grab.y+24},false);
    await page.keyboard.press('Escape');await page.mouse.up();
    near((await saved('image')).x,rotated.x);
    await page.reload();await image.waitFor();await page.locator('.paper.ready').waitFor();
    const reloaded=await image.boundingBox();near(reloaded.width,imageBox.width,1);
    await button('选择对象').click();
    const p=center(reloaded);await page.mouse.click(p.x,p.y);
    await move.press('Shift+ArrowRight');near((await saved('image')).x,rotated.x+10);
    await rotate.press('ArrowLeft');near((await saved('image')).rotation,Math.PI/2-Math.PI/180,.001);

    await button('文档').click();
    const download=page.waitForEvent('download');
    await page.getByRole('menuitem',{name:'导出整个画布'}).click();
    const blob=await readFile(await (await download).path()),board=JSON.parse(blob);
    near(board.strokes.find(s=>s.tool==='text').rotation,Math.PI/2);
    near(board.strokes.find(s=>s.kind==='image').rotation,Math.PI/2-Math.PI/180,.001);
    const fresh=await browser.newPage({locale:'zh-CN',viewport:{width:900,height:700}});
    await enter(fresh,url);await fresh.locator('.paper.ready').waitFor();
    await fresh.getByLabel('导入本机文件',{exact:true}).setInputFiles({name:'对象变换.mileswrite',mimeType:'application/json',buffer:blob});
    const restored=fresh.locator('img[alt="项目图片.png · 1"]');
    await restored.waitFor();
    assert.match(await restored.evaluate(i=>i.style.transform),/rotate/);
    assert.deepEqual(errors,[]);
    console.log(name,'passed pointer preview, cancel, text and image move/scale/rotate, keyboard, undo/redo, reload and backup restore');
  }finally{await browser.close();}
}

try{for(const name of (process.env.WRITE_ENGINES || 'chromium,webkit').split(','))await exercise(name);}
finally{await server.close();}
