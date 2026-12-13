import {tr} from '../locales/i18n.ts';
import {parse,PasswordRequiredError,renderSlideToSvg,ZipSafetyError} from '@web-ppt/core';
import {officeExpandedLimit,pageLimit,previewLimit,type DocumentPage} from './documents';
import {bitmap,imageOf,readData} from './local-media';

const imageHref=/(<image\b[^>]*?\bhref=")([^"]*)"/g;

export async function presentationPages(file:File,progress:(value:string)=>void,preview=false):Promise<DocumentPage[]>{
  progress(tr("正在打开 PowerPoint"));
  // Compound File and ZIP presentations expose embedded bytes through different parser APIs.
  const legacy=new Uint8Array(await file.slice(0,1).arrayBuffer())[0]===0xd0;
  let deck;
  try{
    deck=await parse(file,{keepPackage:!legacy,edit:legacy,embeddedFonts:'source',zip:{maxTotalBytes:officeExpandedLimit}});
  }catch(error){
    if(error instanceof PasswordRequiredError)throw Error(tr("请先在本机解锁 PowerPoint，再导入"));
    if(error instanceof ZipSafetyError && /too-large|too-many|compression-ratio/.test(error.reason))throw Error(tr("PowerPoint 解压后过大，请拆分后导入"));
    throw Error(tr("无法打开 PowerPoint，请检查文件或转存为 PDF"));
  }
  try{
    const {width,height,slides}=deck;
    if(!slides.length)throw Error(tr("PowerPoint 没有可显示的幻灯片"));
    if(!preview && slides.length>pageLimit)throw Error(tr("PowerPoint 超过 ")+pageLimit+tr(" 页，请拆分后导入"));
    if(!Number.isFinite(width+height) || Math.min(width,height)<1 || Math.max(width,height)>8192)throw Error(tr("PowerPoint 页面尺寸超出范围"));

    const scale=Math.min(1,960/Math.max(width,height));
    const pages:DocumentPage[]=[];
    const oldAssets=new Map(deck.editInfo?.assets?.map(asset=>[asset.url,asset]));
    const count=preview?Math.min(2,slides.length):slides.length;
    let total=0;
    for(let i=0;i<count;i++){
      progress(tr("正在打开 PowerPoint · ")+(i+1)+' / '+count);
      const svg=renderSlideToSvg(deck,slides[i],{textMode:'svg'});
      const linked=new Map<string,string>();
      for(const [,,url] of svg.matchAll(imageHref)){
        if(!url.startsWith('blob:') || linked.has(url))continue;
        const asset=deck.package?.assets?.[url] ?? oldAssets.get(url);
        if(asset)linked.set(url,await readData(new Blob([asset.bytes.slice().buffer],{type:asset.mime})));
      }
      // Resolve embedded pictures from package bytes. The SVG only enters the image decoder.
      const standalone=svg.replace(imageHref,(_,prefix:string,url:string)=>
        prefix+(url.startsWith('data:') || url.startsWith('#')?url:linked.get(url) ?? '')+'"');
      const image=await imageOf(await readData(new Blob([standalone],{type:'image/svg+xml'})));
      const c=bitmap(width*scale,height*scale);
      try{
        const ctx=c.getContext('2d')!;
        ctx.fillStyle='white';ctx.fillRect(0,0,c.width,c.height);
        ctx.drawImage(image,0,0,c.width,c.height);
        const raster=c.toDataURL('image/jpeg',.94);
        if((total+=raster.length)>previewLimit)throw Error(tr("PowerPoint 页图过大，请拆分后导入"));
        pages.push({width:width*scale,height:height*scale,image:raster});
      }finally{c.width=c.height=1;}
    }
    return pages;
  }finally{deck.dispose?.();}
}
