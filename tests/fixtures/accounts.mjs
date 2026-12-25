import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { preview as vitePreview } from 'vite';
import { makeAccounts } from '../../server/accounts.mjs';
import { openAccess } from '../../server/access.mjs';
import {workspacePath} from '../../shared/routes.ts';

export const accounts={
  user:{username:process.env.WRITE_USER_USERNAME || 'fixture-user',password:process.env.WRITE_USER_PASSWORD || randomUUID()},
  admin:{username:process.env.WRITE_ADMIN_USERNAME || 'fixture-admin',password:process.env.WRITE_ADMIN_PASSWORD || randomUUID()}
};
const driveScope='https://www.googleapis.com/auth/drive.appdata';
export const fixtureAdminEmail='owner@example.test';
export function testGoogle(origin){
  const google={client_id:'fixture-web',client_secret:randomUUID(),redirect_uris:[origin+'/write/api/auth/google/callback']};
  async function googleRequest(url,init){
    if(url.endsWith('/userinfo')){
      const sub=init.headers.Authorization.split(' ').at(-1).split('.')[0];
      const email=sub==='fixture-owner'?fixtureAdminEmail.toUpperCase():
        sub==='fixture-unverified'?fixtureAdminEmail:'other@example.test';
      return Response.json({sub,email,email_verified:sub!=='fixture-unverified'});
    }
    assert.equal(url,'https://oauth2.googleapis.com/token');
    const code=init.body.get('code') || init.body.get('refresh_token');
    assert(code);
    if(code.endsWith('.notes'))return Response.json({access_token:code,refresh_token:code,expires_in:3600,scope:'openid https://www.googleapis.com/auth/drive.readonly'});
    const allowed=!code.endsWith('.login');
    const refresh=code.endsWith('.existing')?undefined:allowed?code.split('.')[0]+'.drive':undefined;
    return Response.json({access_token:code,refresh_token:refresh,expires_in:3600,scope:allowed?'openid email '+driveScope:'openid email'});
  }
  return {google,googleRequest};
}
export async function fixtureSession(page,url,subject='fixture-person',{tutorial=false}={}){
  assert.equal(new URL(url).hostname,'127.0.0.1');
  const start=await page.request.post(url+'api/auth/google/start',{headers:{Origin:new URL(url).origin},data:{mode:'login'}});
  assert.equal(start.status(),200);
  const auth=new URL((await start.json()).url);
  assert.equal(auth.searchParams.get('scope'),'openid email '+driveScope);
  const result=await page.request.get(auth.searchParams.get('redirect_uri')+'?'+new URLSearchParams({state:auth.searchParams.get('state'),code:subject+'.login'}),{maxRedirects:0});
  assert.equal(result.headers().location,workspacePath+'?google=login-local');
  if(!tutorial)await page.addInitScript(account=>{
    if(location.pathname.startsWith('/write/'))localStorage.setItem('miles-write-tutorial-seen:'+account,'yes');
  },subject);
}
export function preview(config,googleAdminEmail){
  const {credentials,publicKey}=makeAccounts(accounts);
  if(googleAdminEmail)credentials.googleAdminEmail=googleAdminEmail;
  let access;
  return vitePreview({...config,plugins:[...(config.plugins || []),{name:'isolated-journal',configurePreviewServer(server){
    server.httpServer.on('close',()=>access?.close());
    server.middlewares.use((req,res,next)=>{
      if(req.url==='/write/offline-key.json'){res.setHeader('Content-Type','application/json');res.end(JSON.stringify(publicKey));return;}
      if(!/^\/write\/api\/(?:render-performance|session|admin-session|journal|auth\/google\/(?:start|callback)|drive-token|notability-token)(?:\?|$)/.test(req.url))return next();
      const origin='http://127.0.0.1:'+server.httpServer.address().port;
      access??=openAccess({filename:':memory:',credentials,origin,...testGoogle(origin)});
      res.setHeader('Cache-Control','no-store');res.setHeader('Content-Type','application/json');
      access.route(req,res).catch(e=>{res.statusCode=e.status || 500;res.end(JSON.stringify({error:e.message}));});
    });
  }}]});
}
// A page can navigate before enter(). Init scripts survive navigation, so
// install before its first document and never wrap the same Worker twice.
const paperReaders=new WeakSet();
export async function installPaperReader(page){
  if(paperReaders.has(page))return;
  // Playwright WebKit 26.6 on macOS crashes in GPUDevice::contextDestroyed
  // when reloading a GPU worker. Exercise the existing main-thread GPU path.
  const mainThread=process.platform==='darwin' && process.env.WRITE_MAC_WEBKIT_MAIN_THREAD==='1'
    && page.context().browser()?.browserType().name()==='webkit';
  await page.addInitScript(mainThread=>{
    window.navigationTile=(x,y)=>{
      const layer=document.querySelector('main[data-navigating] .navigation-paper');
      if(layer instanceof HTMLCanvasElement)return layer;
      return layer && Array.from(layer.children).find(canvas=>{
        const r=canvas.getBoundingClientRect();
        return x>=r.left && x<r.right && y>=r.top && y<r.bottom;
      });
    };
    window.personalDatabase=()=> 'miles-write-personal:'+JSON.parse(localStorage.getItem('miles-write-google-session')).subject;
    let pending=0;
    const WorkerClass=window.Worker;
    if(WorkerClass)window.Worker=class extends WorkerClass{
      constructor(url,options){
        if(mainThread && options?.name==='write-paper')throw new Error('Worker unavailable in macOS WebKit CI');
        super(url,options);
        if(options?.name!=='write-paper')return;
        const post=this.postMessage.bind(this);
        let outstanding=0;
        this.postMessage=(message,...args)=>{
          if(message.frame){outstanding++;pending++;}
          post(message,...args);
        };
        const drop=()=>{pending-=outstanding;outstanding=0;};
        this.addEventListener('message',e=>{if((e.data==='drawn' || e.data?.type==='drawn') && outstanding){outstanding--;pending--;}else if(e.data==='failed')drop();});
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
  },mainThread);
  paperReaders.add(page);
}
export async function enter(page,url,role='user'){
  await installPaperReader(page);
  if(role==='admin'){
    const res=await page.request.post(new URL('api/admin-session',url).href,{headers:{Origin:new URL(url).origin},data:accounts.admin});
    assert.equal(res.status(),200);
  }else if(new URL(url).hostname==='127.0.0.1')await fixtureSession(page,url);
  else assert.equal((await (await page.request.get(new URL('api/session',url).href)).json()).role,'user','Supply an authenticated Google browser context');
  await page.goto(new URL(role==='admin'?'admin.html':workspacePath,url).href);
  await page.locator('.library [data-board]').first().click();
  await page.waitForFunction(()=>{
    const c=document.querySelector('canvas.paper.ready');
    return c && c.dataset.renderer!=='initializing';
  });
  await page.evaluate(()=>window.paperSettled());
}

// Exercise the published frontend without sending notes or performance data.
export async function enterRenderFixture(page,url){
  if(!process.env.WRITE_URL)return enter(page,url);
  await installPaperReader(page);
  await page.route('**/write/api/**',route=>route.fulfill({json:{role:'user',subject:'fixture-preview'}}));
  await page.addInitScript(()=>localStorage.setItem('miles-write-tutorial-seen:fixture-preview','yes'));
  await page.goto(new URL(workspacePath,url).href);
  await page.locator('.library [data-board]').first().click();
  await page.waitForFunction(()=>{
    const paper=document.querySelector('canvas.paper.ready');
    return paper && paper.dataset.renderer!=='initializing';
  });
  await page.evaluate(()=>window.paperSettled());
}
