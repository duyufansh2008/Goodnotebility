import {videoTypes,type DocumentPage} from './documents';
import {bitmap} from './local-media';
import {tr} from './i18n';

export async function videoPage(file:File){
  const video=document.createElement('video');
  video.muted=true;video.playsInline=true;video.preload='auto';
  const url=URL.createObjectURL(file);
  const type=videoTypes.includes(file.type)?file.type:
    /\.webm$/i.test(file.name)?'video/webm':/\.mov$/i.test(file.name)?'video/quicktime':/\.ogv$/i.test(file.name)?'video/ogg':'video/mp4';
  let timer:ReturnType<typeof setTimeout>;
  try{
    await new Promise<void>((resolve,reject)=>{
      const fail=()=>reject(Error(tr('浏览器无法播放此视频，请转存为兼容的 MP4 或 WebM')));
      video.onerror=fail;
      video.onloadedmetadata=()=>{
        if(!video.videoWidth || !video.videoHeight || !Number.isFinite(video.duration))return fail();
        // iOS can defer decoding the first frame until the user presses Play.
        clearTimeout(timer);timer=setTimeout(resolve,800);
      };
      video.onloadeddata=()=>resolve();
      timer=setTimeout(fail,15000);
      video.src=url;
    });
    const scale=Math.min(720/video.videoWidth,520/video.videoHeight);
    const width=video.videoWidth*scale,height=video.videoHeight*scale;
    const c=bitmap(width,height,1.5),ctx=c.getContext('2d')!;
    ctx.fillStyle='#182330';ctx.fillRect(0,0,c.width,c.height);
    if(video.readyState>=2)ctx.drawImage(video,0,0,c.width,c.height);
    const page:DocumentPage={width,height,image:c.toDataURL('image/jpeg',.86)};
    return {page,type};
  }finally{
    clearTimeout(timer!);video.onloadedmetadata=video.onloadeddata=video.onerror=null;
    video.removeAttribute('src');video.load();URL.revokeObjectURL(url);
  }
}
