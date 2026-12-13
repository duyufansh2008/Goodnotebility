import assert from 'node:assert/strict';
import {chromium,devices,webkit} from 'playwright';
import {fixtureSession,preview} from '../fixtures/accounts.mjs';

const server=await preview({preview:{host:'127.0.0.1',port:0}});
const url='http://127.0.0.1:'+server.httpServer.address().port+'/write/';
try{
  for(const engine of (process.env.WRITE_ENGINES || 'chromium,webkit').split(',')){
    const browser=await ({chromium,webkit})[engine].launch(engine==='webkit'?{executablePath:process.env.WRITE_WEBKIT}:{});
    try{
      for(const mode of ['plain','WebGL','CSS fallback']){
        const page=await browser.newPage({...devices['iPhone 13'],defaultBrowserType:undefined,locale:'zh-HK',serviceWorkers:'block'});
        try{
          if(mode!=='plain')await page.addInitScript(()=>localStorage.setItem('miles-write-render-settings-v1',JSON.stringify({powerSaving:false})));
          if(mode==='CSS fallback')await page.addInitScript(()=>{
            const original=HTMLCanvasElement.prototype.getContext;
            HTMLCanvasElement.prototype.getContext=function(type,...options){
              return type.startsWith('webgl')?null:original.call(this,type,...options);
            };
          });
          await fixtureSession(page,url);
          await page.goto(url+'settings.html');
          const nav=page.locator('.settings-navigation');
          await nav.waitFor();
          const layout=async wide=>{
            const data=await page.evaluate(()=>{
              const nav=document.querySelector('.settings-navigation'),pane=document.querySelector('.settings-detail');
              const rect=nav.getBoundingClientRect(),body=pane.getBoundingClientRect();
              const buttons=[...nav.querySelectorAll('button')].map(el=>el.getBoundingClientRect());
              return {count:buttons.length,wide:buttons[0].top!==buttons[1].top,
                fits:body.right<=innerWidth+1 && body.bottom<=innerHeight+1 && rect.right<=innerWidth+1 &&
                  buttons.every(b=>b.height>=44 && b.left>=0 && b.right<=innerWidth+1)};
            });
            assert.deepEqual(data,{count:5,wide,fits:true});
          };
          await layout(false);
          await page.setViewportSize({width:1024,height:768});
          await layout(true);
          await page.getByRole('combobox',{name:'紙張顏色'}).tap();
          await page.getByRole('option',{name:'黑色',exact:true}).tap();
          await page.waitForFunction(()=>getComputedStyle(document.querySelector('.settings-paper')).backgroundColor==='rgb(37, 37, 40)');
          await page.setViewportSize({width:390,height:844});
          await layout(false);
          await nav.getByRole('button',{name:'效能'}).tap();
          await page.locator('[data-section=performance]').waitFor();
          await page.reload();
          await page.locator('[data-section=performance]').waitFor();
          await nav.getByRole('button',{name:'畫板',exact:true}).tap();
          const rename=page.getByRole('button',{name:'重新命名「畫板 1」',exact:true});
          await rename.tap();
          const input=page.getByRole('textbox',{name:'畫板名稱',exact:true});
          await input.fill('我的筆記');
          const inputStyle=await input.evaluate(el=>{
            const input=getComputedStyle(el);
            const shell=getComputedStyle(el.closest('[data-glass-host],.plain-input'));
            return {appearance:input.appearance,border:input.borderTopWidth,outline:input.outlineStyle,
              focused:document.activeElement===el,shellOutline:shell.outlineStyle,shellRadius:parseFloat(shell.borderTopLeftRadius)>0};
          });
          assert.deepEqual(inputStyle,{appearance:'none',border:'0px',outline:'none',focused:true,shellOutline:'solid',shellRadius:true});
          await page.getByRole('button',{name:'儲存名稱',exact:true}).tap();
          const remove=page.getByRole('button',{name:'刪除「我的筆記」',exact:true});
          await remove.waitFor();

          await page.evaluate(()=>{
            window.firstAlertFrame=new Promise(resolve=>{
              const observer=new MutationObserver(()=>{
                const pane=document.querySelector('[role=alertdialog]');
                if(!pane?.matches(':popover-open'))return;
                observer.disconnect();
                requestAnimationFrame(()=>{
                  const cancel=pane.querySelector('[data-glass-pick]');
                  const rect=cancel.getBoundingClientRect();
                  const hit=document.elementFromPoint(rect.x+rect.width/2,rect.y+rect.height/2);
                  const style=getComputedStyle(pane);
                  resolve({top:pane.contains(hit),opacity:style.opacity,focused:pane.contains(document.activeElement),
                    tint:style.getPropertyValue('--glass-card-tint').trim()});
                });
              });
              observer.observe(document.body,{subtree:true,childList:true,attributes:true,attributeFilter:['data-open','data-starting-style','popover']});
            });
          });
          await remove.tap();
          const dialog=page.getByRole('alertdialog',{name:'要刪除「我的筆記」嗎？',exact:true});
          await dialog.waitFor();
          assert.deepEqual(await page.evaluate(()=>window.firstAlertFrame),{top:true,opacity:'1',focused:true,tint:mode==='plain'?'':'94%'});
          await dialog.getByRole('button',{name:'取消',exact:true}).tap();
          await dialog.waitFor({state:'hidden'});
          await remove.waitFor();
          await remove.tap();
          await dialog.getByRole('button',{name:'刪除畫板',exact:true}).tap();
          await page.getByText('尚未建立畫板',{exact:true}).waitFor();
          console.log(engine,mode,'first-frame foreground, focus, rename and delete passed');
        }finally{await page.close();}
      }
    }finally{await browser.close();}
  }
}finally{await server.close();}
