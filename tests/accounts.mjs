import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { preview as vitePreview } from 'vite';
import { makeAccounts } from '../server/accounts.mjs';
import { openAccess } from '../server/access.mjs';

export const accounts={
  user:{username:process.env.WRITE_USER_USERNAME || 'fixture-user',password:process.env.WRITE_USER_PASSWORD || randomUUID()},
  admin:{username:process.env.WRITE_ADMIN_USERNAME || 'fixture-admin',password:process.env.WRITE_ADMIN_PASSWORD || randomUUID()}
};
export function preview(config){
  const {credentials,publicKey}=makeAccounts(accounts);
  let access;
  return vitePreview({...config,plugins:[...(config.plugins || []),{name:'isolated-journal',configurePreviewServer(server){
    server.httpServer.on('close',()=>access?.close());
    server.middlewares.use((req,res,next)=>{
      if(req.url==='/write/offline-key.json'){res.setHeader('Content-Type','application/json');res.end(JSON.stringify(publicKey));return;}
      if(!/^\/write\/api\/(session|journal)(\?|$)/.test(req.url))return next();
      access??=openAccess({filename:':memory:',credentials,origin:'http://127.0.0.1:'+server.httpServer.address().port});
      res.setHeader('Cache-Control','no-store');res.setHeader('Content-Type','application/json');
      access.route(req,res).catch(e=>{res.statusCode=e.status || 500;res.end(JSON.stringify({error:e.message}));});
    });
  }}]});
}
export async function installPaperReader(page){
  await page.addInitScript(()=>{
    window.navigationTile=(x,y)=>{
      const layer=document.querySelector('main[data-navigating] .navigation-paper');
      if(layer instanceof HTMLCanvasElement)return layer;
      return layer && Array.from(layer.children).find(canvas=>{
        const r=canvas.getBoundingClientRect();
        return x>=r.left && x<r.right && y>=r.top && y<r.bottom;
      });
    };
    let pending=0;
    const WorkerClass=window.Worker;
    if(WorkerClass)window.Worker=class extends WorkerClass{
      constructor(url,options){
        super(url,options);
        if(options?.name!=='write-paper')return;
        const post=this.postMessage.bind(this);
        let outstanding=0;
        this.postMessage=(message,...args)=>{
          if(message.frame){outstanding++;pending++;}
          post(message,...args);
        };
        const drop=()=>{pending-=outstanding;outstanding=0;};
        this.addEventListener('message',e=>{if((e.data==='drawn' || typeof e.data==='object') && outstanding){outstanding--;pending--;}else if(e.data==='failed')drop();});
        this.addEventListener('error',drop);
        const terminate=this.terminate.bind(this);
        this.terminate=()=>{drop();terminate();};
      }
    };
    window.paperSettled=async()=>{
      let quiet=0;
      for(let i=0;quiet<3 && i<300;i++){await new Promise(requestAnimationFrame);quiet=pending?0:quiet+1;}
      if(quiet<3)throw Error('Paper worker still busy');
    };
    window.paperPixels=(paper)=>{
      const source=paper.dataset.renderer?.startsWith('webgpu') ? document.querySelector('.gpu-paper') : paper;
      const copy=document.createElement('canvas');copy.width=source.width;copy.height=source.height;
      const ctx=copy.getContext('2d',{willReadFrequently:true});ctx.drawImage(source,0,0);
      if(source!==paper && paper.hasAttribute('data-pencil-preview')){
        ctx.drawImage(paper,0,0);
        const tip=document.querySelector('.pencil-tip'),k=paper.width/paper.clientWidth;
        if(tip && !tip.hidden){const r=tip.getBoundingClientRect();ctx.drawImage(tip,Math.round(r.x*k),Math.round(r.y*k));}
      }
      return ctx;
    };
  });
}
export async function enter(page,url,role='user'){
  await installPaperReader(page);
  const env='WRITE_'+role.toUpperCase();
  assert(!process.env.WRITE_URL || (process.env[env+'_USERNAME'] && process.env[env+'_PASSWORD']),'Set the test account for a remote URL');
  const res=await page.request.post(new URL('api/session',url).href,{headers:{Origin:new URL(url).origin},data:accounts[role]});
  assert.equal(res.status(),200);
  await page.goto(url);
  await page.waitForFunction(()=>{
    const c=document.querySelector('canvas.paper.ready');
    return c && c.dataset.renderer!=='initializing';
  });
  await page.evaluate(()=>window.paperSettled());
}
