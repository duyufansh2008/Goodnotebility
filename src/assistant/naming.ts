import {scoped} from '../app/access';
import type {Drawing} from '../canvas/canvas';
import type {Scene} from '../canvas/scene';
import {pageFrames, type DocumentItem} from '../documents/documents';
import {union, type Box} from '../ink/ink';
import {language, tr} from '../locales/i18n';
import {snapshot} from './ai-snapshot';
import {genericName, previewPages} from './assistant-media';

export function currentDocument(engine: Drawing, canvas: HTMLCanvasElement, documents: DocumentItem[]){
  const {x,y,zoom}=engine.camera,right=x+canvas.clientWidth/zoom,bottom=y+canvas.clientHeight/zoom;
  documents=documents.filter(doc=>doc.kind!=='recording');
  let nearest:DocumentItem|undefined,distance=Infinity;
  for(const doc of documents)for(const {box} of pageFrames(doc)){
    if(box.right<x || box.x>right || box.bottom<y || box.y>bottom)continue;
    const cx=(x+right)/2,cy=(y+bottom)/2;
    const d=Math.hypot(Math.max(box.x-cx,0,cx-box.right),Math.max(box.y-cy,0,cy-box.bottom));
    if(d<=distance){distance=d;nearest=doc;}
  }
  return nearest ?? (engine.scene.entries.size?undefined:documents.at(-1));
}
export async function summarizeBoard(
  scene: Scene, documents: DocumentItem[], doc: DocumentItem | undefined,
  signal: AbortSignal, enabled: () => boolean
){
  if(doc?.kind==='recording')doc=undefined;
  documents=documents.filter(d=>d.kind!=='recording');
  const notes:string[]=[];
  let remaining=1600;
  for(const {stroke} of scene.entries.values())if(stroke.tool==='text' && remaining>0){
    const part=stroke.text.slice(0,remaining);notes.push(part);remaining-=part.length;
  }
  const files=documents.filter(d=>!genericName(d.name)).map(d=>d.name).join(language==='en'?', ':'、').slice(0,500);
  const context=[files && tr("画板资料：")+files,...notes,doc && tr("本次资料：")+doc.name].filter(Boolean).join('\n').slice(0,2400);
  let pages:string[]=[];
  if(doc)pages=await previewPages(doc);
  else if(!notes.length){
    let bounds:Box|undefined;
    for(const {stroke,box} of scene.entries.values())if(stroke.tool!=='eraser')bounds=union(bounds,box);
    if(!bounds)throw Error(tr("画板上还没有可总结的内容"));
    const zoom=Math.max(.125,Math.min(2,960/Math.max(1,bounds.right-bounds.x),680/Math.max(1,bounds.bottom-bounds.y)));
    pages=[await snapshot(scene,{x:bounds.x-24/zoom,y:bounds.y-24/zoom,zoom},1008,728)];
  }
  if(signal.aborted || !enabled() || localStorage.getItem(scoped('miles-write-ai-naming'))!=='yes')throw Error();
  const response=await fetch('./api/name',{method:'POST',headers:{'Content-Type':'application/json'},signal,body:JSON.stringify({language,context,pages})});
  const data=await response.json();
  if(!response.ok)throw Error(tr(data.error || "命名暂时不可用"));
  return data as {board:string;file:string;summary:string};
}
