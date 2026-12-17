import {nativeTools,nativePrompts} from '../../server/native-tutor.mjs';
import {readFileSync, writeFileSync} from 'node:fs';
import {tutorTools, interactivePrompt, studyInstructions} from '../../server/canvas-tools.mjs';

const file = new URL('../MilesWrite/TutorTools.json',import.meta.url);
const text = JSON.stringify({tools:tutorTools,interactivePrompt,studyInstructions,nativeTools,nativePrompts},null,2)+'\n';
if(process.argv.includes('--check')){
  if(readFileSync(file,'utf8')!==text)throw Error('Refresh iPad tools using node ios/ci/tutor.mjs');
}else writeFileSync(file,text);
