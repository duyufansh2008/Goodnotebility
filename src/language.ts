export type Language='zh-Hans'|'zh-Hant'|'en';

export function preferredLanguage(tags:readonly string[]):Language{
  for(const tag of tags){
    try{
      const locale=new Intl.Locale(tag);
      if(locale.language==='en')return 'en';
      if(locale.language==='zh')return locale.maximize().script==='Hant'?'zh-Hant':'zh-Hans';
    }catch{/* Skip unusable entries and try the next browser preference. */}
  }
  return 'en';
}

export function requestLanguage(value:unknown,header=''):Language{
  if(value==='en' || value==='zh-Hant' || value==='zh-Hans')return value;
  const ranked=header.split(',').map(part=>{
    const [tag,weight]=part.trim().split(';');
    return {tag,quality:weight===undefined?1:Number(weight.trim().replace(/^q=/i,''))};
  }).filter(p=>p.quality>0 && p.quality<=1).sort((a,b)=>b.quality-a.quality);
  return preferredLanguage(ranked.map(p=>p.tag));
}
