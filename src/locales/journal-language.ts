import {language} from './i18n.ts';
import {releaseNotes,releasePrefix} from '../../shared/releases.ts';
import {journalMessages} from './journal.ts';
import type {TextItem} from '../text/text';

let originals:Map<string,string>|undefined;
export function displayedText(item:TextItem):string{
  if(language==='zh-Hans' || !item.id.startsWith(releasePrefix))return item.text;
  originals??=new Map(releaseNotes().map(note=>[note.id,note.text]));
  const translations=journalMessages[item.id.slice(releasePrefix.length)];
  return translations && originals.get(item.id)===item.text?translations[language==='en'?1:0]:item.text;
}
