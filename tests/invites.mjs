import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { preview as vitePreview } from 'vite';
import { makeInvites } from '../server/invites.mjs';
import { openAccess } from '../server/access.mjs';

export const codes={user:process.env.WRITE_USER_INVITE || randomUUID(),admin:process.env.WRITE_ADMIN_INVITE || randomUUID()};
export function preview(config){
  const {credentials,publicKey}=makeInvites(codes.user,codes.admin);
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
    window.paperPixels=(paper)=>{
      const source=paper.dataset.renderer==='webgpu' ? document.querySelector('.gpu-paper') : paper;
      const copy=document.createElement('canvas');copy.width=source.width;copy.height=source.height;
      const ctx=copy.getContext('2d',{willReadFrequently:true});ctx.drawImage(source,0,0);return ctx;
    };
  });
}
export async function enter(page,url,role='user'){
  await installPaperReader(page);
  assert(!process.env.WRITE_URL || process.env[role==='admin'?'WRITE_ADMIN_INVITE':'WRITE_USER_INVITE'],'Set the test invitation for a remote URL');
  const res=await page.request.post(new URL('api/session',url).href,{headers:{Origin:new URL(url).origin},data:{code:codes[role]}});
  assert.equal(res.status(),200);
  await page.goto(url);
}
