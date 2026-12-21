export type Language='zh-Hans'|'zh-Hant'|'en';
export type MessageTable=Readonly<Record<string,readonly [traditional:string,english:string]>>;

// Source keys are also the Simplified Chinese fallback. Callers supply their
// own catalog and language so a request never reads a window/worker preference.
export function translateFrom(messages:MessageTable,language:Language,source:string,
                              values?:readonly (string|number)[]):string{
  const entry=Object.hasOwn(messages,source)?messages[source]:undefined;
  const text=entry && language!=='zh-Hans'?entry[language==='en'?1:0]:source;
  return values?.length?text.replace(/\{(\d+)\}/g,(_,i)=>String(values[Number(i)])):text;
}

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
