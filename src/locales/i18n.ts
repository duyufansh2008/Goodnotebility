import {preferredLanguage,type Language} from '../../shared/language.ts';
import {messages} from './messages.ts';

// The window resolves the preference once. Its paper worker receives this same snapshot at startup.
export let language=preferredLanguage(globalThis.navigator?.languages?.length
  ? navigator.languages : [globalThis.navigator?.language ?? 'en']);

export function initializeWorkerLanguage(windowLanguage:Language){
  language=windowLanguage;
}

export function translate(language:Language,source:string,...values:(string|number)[]):string{
  const entry=Object.hasOwn(messages,source)?messages[source]:undefined;
  const text=entry && language!=='zh-Hans'?entry[language==='en'?1:0]:source;
  return values.length?text.replace(/\{(\d+)\}/g,(_,i)=>String(values[Number(i)])):text;
}

export const tr=(source:string,...values:(string|number)[])=>translate(language,source,...values);
