import assert from 'node:assert/strict';
import {chromium,webkit} from 'playwright';
import {createServer} from 'vite';

const server=await createServer({server:{host:'127.0.0.1',port:0}});
await server.listen();
const url='http://127.0.0.1:'+server.httpServer.address().port+'/write/eraser-fixture';
try{
  for(const engine of [chromium,webkit]){
    const browser=await engine.launch(engine===webkit?{executablePath:process.env.WRITE_WEBKIT}:{});
    try{
      const page=await browser.newPage();
      await page.route(url,r=>r.fulfill({contentType:'text/html',body:'<!doctype html>'}));
      await page.goto(url);
      const frames=await page.evaluate(async()=>{
        const {Scene}=await import('/write/src/scene.ts');
        const {prepareMove,transformInk}=await import('/write/src/lasso.ts');
        const {validateBackup}=await import('/write/src/ink.ts');
        const point=(x,y)=>({x,y,t:0,p:1,alt:1.57,az:0,roll:0});
        const line=(id,x,y,endX,endY,tool='pencil')=>({id,tool,size:10,angle:0,points:[point(x,y),point(endX,endY)]});
        const scene=new Scene();
        const ink=line('001',20,60,100,60);
        // Destination line under the carried gap and a stationary eraser ahead.
        for(const s of [ink,line('002',160,30,160,90),line('003',60,20,60,100,'eraser'),line('004',180,20,180,100,'eraser')])scene.set(s,true);
        const sample=(...coords)=>{
          const ctx=scene.tile(0,0,1).canvas.getContext('2d');
          return coords.map(([x,y])=>ctx.getImageData(x,y,1,1).data[3]>100);
        };
        const frames=[sample([60,60],[80,60])];
        const move=(s,x,scale=1)=>{
          const [next]=transformInk(prepareMove(scene.entries.values(),[s]),{x,y:0,scale,anchor:{x:0,y:60}});
          scene.set(s,false);scene.set(next,true);
          return next;
        };
        const first=move(ink,100);
        frames.push(sample([160,60],[160,40],[180,60],[80,60]));
        const second=move(first,20);
        frames.push(sample([180,60],[200,60],[160,40]));
        const scaled=move(second,0,2);
        frames.push(sample([360,60],[400,60]));
        const copy=new Scene();
        for(const s of validateBackup(JSON.parse(JSON.stringify({format:'miles-write',version:4,strokes:scene.all()}))))copy.set(s,true);
        const ctx=copy.tile(0,0,1).canvas.getContext('2d');
        frames.push([360,400].map(x=>ctx.getImageData(x,60,1,1).data[3]>100));
        scene.set(line('005',400,30,400,90,'eraser'),true);
        frames.push(sample([400,60]));
        return frames;
      });
      assert.deepEqual(frames,[[false,true],[true,true,true,false],[false,true,true],[false,true],[false,true],[false]]);
      console.log(engine.name(),'stationary and carried erasure pixels passed');
    }finally{await browser.close();}
  }
}finally{await server.close();}
