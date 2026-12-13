import katex from 'katex';
import {layoutTeXSync, render} from 'katex-canvas';
import {safeMath} from './math-syntax';
import type {RasterContext} from '../render/raster';

// Give the window and the paper worker the exact same fonts before either measures glyphs.
export async function loadMathFonts() {
  const fontSet=typeof document==='undefined'?(globalThis as unknown as {fonts:FontFaceSet}).fonts:document.fonts;
  const fonts=import.meta.glob<string>('/node_modules/katex/dist/fonts/*.woff2',{
    eager:true,query:'?url',import:'default'
  });
  await Promise.all(Object.entries(fonts).map(async ([file,url])=>{
    const [,family,style]=file.match(/(KaTeX_\w+)-(\w+)\.woff2$/)!;
    const face=new FontFace(family,`url(${JSON.stringify(url)})`,{
      weight:style.includes('Bold')?'bold':'normal',
      style:style.includes('Italic')?'italic':'normal'
    });
    fontSet.add(await face.load());
  }));
}

export function typeset(ctx:RasterContext,tex:string,size:number,displayMode:boolean) {
  try{
    return layoutTeXSync(katex,ctx,tex,{
      fontSize:size*1.21,katexOptions:{...safeMath,displayMode,throwOnError:true}
    });
  }catch{return undefined;}
}

export {render};
