import {preferredLanguage,translateFrom,type Language} from '../../shared/language.ts';
import {messages} from './messages.ts';

// The window resolves the preference once. Its paper worker receives this same snapshot at startup.
export let language=preferredLanguage(globalThis.navigator?.languages?.length
  ? navigator.languages : [globalThis.navigator?.language ?? 'en']);

export function initializeWorkerLanguage(windowLanguage:Language){
  language=windowLanguage;
}

export function translate(language:Language,source:string,...values:(string|number)[]):string{
  return translateFrom(messages,language,source,values);
}

export const tr=(source:string,...values:(string|number)[])=>translateFrom(messages,language,source,values);
