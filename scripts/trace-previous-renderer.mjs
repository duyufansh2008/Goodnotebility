// Adapt the frozen renderer at the same input and submission boundaries as canvas.ts.
export function tracePreviousRenderer(source) {
  const replace=(before,after)=>{
    if (source.split(before).length!==2) throw Error('Previous renderer probe anchor changed: '+before);
    source=source.replace(before,after);
  };
  replace("import { prepareMath }", "import {discardPencil, writingDelivered, finishWriting, metric, navigationDelivered, resetNavigationFps, pencilDelivered, pencilStarted, takePencil} from './render/diagnostics';\nimport { prepareMath }");
  replace('sequence:number;presented?', "sequence:number;pencil?:ReturnType<typeof takePencil>;presented?");
  replace('this.presented(frame.presented);','if(this.active)writingDelivered();pencilDelivered(frame.pencil);\n          this.presented(frame.presented);');
  replace('if(area)paperPainted(this.gpu!.canvas,this.camera,area,this.ratio,this.pencilPreview,true);',`if(area){
        writingDelivered();pencilDelivered(takePencil(this.canvas,this.active!.id));
        paperPainted(this.gpu!.canvas,this.camera,area,this.ratio,this.pencilPreview,true);
      }`);
  replace('const presented=this.nextPresentation;', 'const presented=this.nextPresentation;\n    const pencil=takePencil(this.canvas);');
  replace('sequence:this.pencilPreview.sequence,presented};','sequence:this.pencilPreview.sequence,presented,pencil};');
  replace('this.presented(presented);','if(this.active)writingDelivered();pencilDelivered(pencil);\n        this.presented(presented);');
  replace('const cost=Math.max(performance.now()-start,this.workerCost);','if(area)metric(\'cpuMs\',performance.now()-start);\n    const cost=Math.max(performance.now()-start,this.workerCost);');
  replace('finger?:{nativeId?:number}) {','finger?:{nativeId?:number},trustedPenTime?:number) {');
  replace('this.active={...settings,id:newId(),points:[p]};','this.active={...settings,id:newId(),points:[p]};\n    pencilStarted(this.canvas,this.active.id,trustedPenTime);');
  replace('else this.begin(p,pos,e.pointerId);','else this.begin(p,pos,e.pointerId,undefined,e.isTrusted && e.pointerType===\'pen\'?e.timeStamp:undefined);');
  replace('if(!paired) this.begin({...p,roll:0},pos);','if(!paired) this.begin({...p,roll:0},pos,undefined,undefined,event.isTrusted?event.timeStamp:undefined);');
  replace('p.t>=this.lastEnd) this.begin(p,pos,e.pointerId);','p.t>=this.lastEnd) this.begin(p,pos,e.pointerId,undefined,e.isTrusted?e.timeStamp:undefined);');
  replace('finish(keep=true) {','finish(keep=true) {\n    if(this.active)finishWriting();if(!keep)discardPencil(this.canvas);');
  replace('    const surface=canvas.parentElement!;', '    const surface=canvas.parentElement!;\n    this.navigationPaper.mount(surface);');
  replace('    if(!paper.layer.isConnected)this.canvas.before(paper.layer);','');
  replace('      if(!this.navigationPaper.layer.isConnected)this.canvas.before(this.navigationPaper.layer);','');
  replace("  private clearNavigationPaper(){\n    this.canvas.parentElement?.removeAttribute('data-navigating');",
    "  private clearNavigationPaper(){\n    this.navigationPaper.hide(this.gpu?.name==='webgpu-worker');");
  replace('  changed(interactive=false) {','  changed(interactive=false) {\n    this.navigationPaper.cancelHandoff();');
  replace('    const mapping=paper.present','    this.moved({...this.camera},true);\n    const mapping=paper.present');
  replace('    if(interactive && !starting)this.navigationPaper.position(this.camera);\n    this.moved({...this.camera});',
    '    if(!interactive)this.moved({...this.camera});');
  replace("    this.canvas.parentElement?.setAttribute('data-navigating','');",
    "    const host=this.canvas.parentElement;\n    if(host && !host.hasAttribute('data-navigating'))host.setAttribute('data-navigating','');");
  replace('private moved: (c:Camera)=>void','private moved: (c:Camera,moving?:boolean)=>void');
  replace('    navigationPainted(this.camera,mapping);','    navigationPainted(this.camera,mapping);\n    navigationDelivered();');
  replace('    this.interactiveNavigation=this.navigating=false;',
    '    this.interactiveNavigation=this.navigating=false;\n    resetNavigationFps();\n    this.moved({...this.camera});');
  return source.replaceAll(/pigment\(\w+,s\.tool,s\.color\)/g,'pigment(s)');
}

export function tracePreviousGPU(path,source) {
  const edit=(before,after)=>{
    if (source.split(before).length!==2) throw Error('Previous GPU probe anchor changed: '+path+' '+before);
    source=source.replace(before,after);
  };
  switch (path) {
    case 'src/render/device.ts':
      edit('const device=await adapter.requestDevice();',`let device:GPUDevice;
    try{device=await adapter.requestDevice(detailed && adapter.features.has('timestamp-query')?{requiredFeatures:['timestamp-query']}:{});}
    catch(error){
      if(!detailed)throw error;
      const fallback=await navigator.gpu.requestAdapter({powerPreference:'low-power'});
      if(!fallback)throw error;
      device=await fallback.requestDevice();
    }`);
      edit('onLost:()=>void)', "onLost:()=>void,detailed=typeof window!=='undefined' && readRenderSettings().recording)");
      source="import {readRenderSettings} from './preferences.mjs';\n"+source;
      break;
    case 'src/render/paper-frame.ts':
      edit("import type {Language}", "import type {GPUStats} from './gpu-work';\nimport type {Language}");
      edit("output:OffscreenCanvas;language:Language", "output:OffscreenCanvas;language:Language;detailed:boolean");
      edit("'ready'|'drawn'|'failed'", "'ready'|'drawn'|'failed'|{timing:GPUStats}");
      break;
    case 'src/render/paper.worker.ts':
      edit("renderPaper(data.output,()=>reply('failed'))", "renderPaper(data.output,()=>reply('failed'),data.detailed,timing=>reply({timing}))");
      break;
    case 'src/render/paper-display.ts':
      edit('type Draw=', `import {recording,reportPaperGPU} from './diagnostics';
type Draw=`);
      edit('      clearTimeout(timer);\n      if(data===', '      if(typeof data===\'object\'){reportPaperGPU(data.timing);return;}\n      clearTimeout(timer);\n      if(data===');
      edit('post({output,language}', 'post({output,language,detailed:recording}');
      edit('await renderPaper(canvas,lost);','await renderPaper(canvas,lost,recording,reportPaperGPU);');
      break;
    case 'src/render/pencil-preview.ts':
      edit("pigment(target,'pencil',s.color)",'pigment(s)');
      break;
    case 'src/render/paper.ts':
      // The pinned renderer uses a full-size background, so its base origin is (0, 0).
      edit('graphitePixels, nib','pigment, nib');
      edit(',grain:GPUTexture|undefined','');
      edit('grain?.destroy();','');
      edit(/    grain=texture[\s\S]*?let graphiteColor='';/,'');
      edit(',{binding:6,resource:grain!.createView()},{binding:7,resource:repeat}','');
      edit(/const hex=stroke\.color[^;]+;/,'const hex=pigment(stroke);');
      edit(/      if\(tool===1 && graphiteColor!==hex\)\{[\s\S]*?\n      \}/,'');
      edit('camera.x%32,camera.y%32,x,y','x,y,0,0');
      edit("import { raster,", "import {gpuWork,type GPUStats} from './gpu-work';\nimport { raster,");
      edit("output:Raster,onLost:()=>void)", "output:Raster,onLost:()=>void,detailed=false,completed?:(timing:GPUStats)=>void)");
      edit("await acquireDevice(onLost);", "await acquireDevice(onLost,detailed);\n  const telemetry=detailed?gpuWork(device,true,completed!):undefined;");
      edit("    context.unconfigure();release();","    telemetry?.close();context.unconfigure();release();");
      edit("    function upload(target", "    let uploads=0,hits=0,misses=0;\n    function upload(target");
      edit("      if(width && height)device.queue", "      if(detailed)uploads+=width*height*4;\n      if(width && height)device.queue");
      edit("      const encoder=device.createCommandEncoder();", `      uploads=hits=misses=0;
      const tracked=telemetry?.frame();
      const encoder=tracked?.encoder ?? device.createCommandEncoder();
      const passOf=(descriptor:GPURenderPassDescriptor,last=false)=>tracked?tracked.pass(descriptor,last):encoder.beginRenderPass(descriptor);`);
      edit('const pass=encoder.beginRenderPass({colorAttachments:[{view:base.createView()', 'const pass=passOf({colorAttachments:[{view:base.createView()');
      edit("            if(cached.revision!==tile.revision){","            if(cached.revision!==tile.revision){\n              misses++;");
      edit("              cached.revision=tile.revision;\n            }","              cached.revision=tile.revision;\n            }else hits++;");
      edit("const pass=encoder.beginRenderPass({colorAttachments:[{view:target.createView(),loadOp:'clear',storeOp:'store',clearValue:[0,0,0,0]}]});","const pass=passOf({colorAttachments:[{view:target.createView(),loadOp:'clear',storeOp:'store',clearValue:[0,0,0,0]}]},true);");
      edit("      device.queue.submit([encoder.finish()]);", `      if(tracked){
        let resident=0;
        for(const t of [blank,base,mask,tip,grain])if(t)resident+=t.width*t.height*(t.format==='r8unorm'?1:4);
        for(const {texture:t} of tiles.values())resident+=t.width*t.height*4;
        tracked.submit({pending:telemetry!.pending+1,uploads,resident,hits,misses});
      }else device.queue.submit([encoder.finish()]);`);
      break;
  }
  return source;
}
