import {tr} from '../locales/i18n.ts';
// Keep PDF.js's offline character maps and fallback fonts in one lazily loaded asset.
const resources=import.meta.glob('/node_modules/pdfjs-dist/{cmaps/*.bcmap,standard_fonts/*.{pfb,ttf}}',{
  eager:true,query:'?url&inline',import:'default'
}) as Record<string,string>;

export function resource(dir:string,name:string){
  const url=resources['/node_modules/pdfjs-dist/'+dir+'/'+name];
  if(!url)throw Error(tr("缺少 PDF 字体资源"));
  return Uint8Array.from(atob(url.slice(url.indexOf(',')+1)),ch=>ch.charCodeAt(0));
}
