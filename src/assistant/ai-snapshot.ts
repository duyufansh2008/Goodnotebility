import { overlap, type Camera } from '../ink/ink';
import {drawPageMarks,pageMarks} from '../documents/pdf-ink';
import { visibleFrames,type DocumentItem } from '../documents/documents';
import { pageImage,imageOf } from '../documents/local-media';
import { Scene, surface } from '../canvas/scene';
import { rotateCanvas } from '../canvas/rotation';
import {leafWidth,leafHeight} from '../documents/book-spread';
import { pendingMath } from '../text/canvas-math';

// Freeze the visible document frames and committed ink before the dialog or on-screen keyboard can resize the view.
type OpenBook={doc:DocumentItem;scale:number;render:()=>Promise<HTMLCanvasElement>};
export async function snapshot(scene:Scene,camera:Camera,width:number,height:number,book?:OpenBook,turns=new Map<string,number>()) {
  const scale=Math.min(2,2048/Math.max(width,height));
  const ink=surface(),out=surface();
  out.width=ink.width=Math.max(1,Math.round(width*scale));
  out.height=ink.height=Math.max(1,Math.round(height*scale));
  const box={x:camera.x,y:camera.y,right:camera.x+width/camera.zoom,bottom:camera.y+height/camera.zoom};
  const marks=pageMarks(scene.bookInk.values());
  const frames=[...scene.documents.values()].sort((a,b)=>a.id.localeCompare(b.id))
    .filter(doc=>doc.kind!=='recording' && doc.id!==book?.doc.id).flatMap(d=>visibleFrames(d,turns.get(d.id))).filter(f=>overlap(f.box,box));
  try{
    const math=pendingMath();
    if(math){
      const frozen=scene.all();
      await math.catch(()=>{});
      scene=new Scene();
      for(const item of frozen)if(item.tool!=='document')scene.set(item,true);
    }
    scene.paint(ink.getContext('2d')!,camera,scale,{x:0,y:0,right:out.width,bottom:out.height});
    const ctx=out.getContext('2d')!;
    ctx.fillStyle='#f6f7f9';ctx.fillRect(0,0,out.width,out.height);
    const k=camera.zoom*scale;
    ctx.setTransform(k,0,0,k,-camera.x*k,-camera.y*k);
    ctx.fillStyle='#c9cdd3';ctx.beginPath();
    for(let y=Math.floor(box.y/24)*24+12;y<box.bottom;y+=24)
      for(let x=Math.floor(box.x/24)*24+12;x<box.right;x+=24){ctx.moveTo(x+.7/camera.zoom,y);ctx.arc(x,y,.7/camera.zoom,0,Math.PI*2);}
    ctx.fill();
    for(const frame of frames){
      const {doc,index,page,rect}=frame;
      const img=await imageOf(await pageImage(doc,index));
      ctx.save();rotateCanvas(ctx,doc);
      ctx.drawImage(img,rect.x,rect.y,page.width,page.height);
      const strokes=marks.get(doc.id+'-'+index);
      if(doc.kind==='pdf' && strokes){
        const layer=document.createElement('canvas');
        drawPageMarks(layer,frame,strokes);ctx.drawImage(layer,rect.x,rect.y,page.width,page.height);
        layer.width=layer.height=1;
      }
      ctx.restore();
    }
    if(book){
      const spread=await book.render();
      ctx.save();rotateCanvas(ctx,book.doc);
      ctx.drawImage(spread,book.doc.x,book.doc.y,leafWidth*2*book.scale,leafHeight*book.scale);
      ctx.restore();spread.width=spread.height=1;
    }
    ctx.resetTransform();ctx.drawImage(ink,0,0);
    return out.toDataURL('image/jpeg',.86);
  }finally{out.width=out.height=ink.width=ink.height=1;}
}
