import {mathSpans} from './math-syntax.ts';
import type {Item} from '../ink/ink';

export let canvasMath:typeof import('./canvas-math-renderer')|undefined;
let pending:Promise<void>|undefined;
export const pendingMath=()=>pending;

// Plain boards never have to fetch the math renderer or load its fonts.
export function prepareMath(items:Iterable<Item|string>) {
  if(canvasMath)return;
  for(const item of items){
    const source=typeof item==='string'?item:item.tool==='text'?item.text:'';
    if(mathSpans(source).next().done)continue;
    return pending??=import('./canvas-math-renderer').then(async renderer=>{
      await renderer.loadMathFonts();
      canvasMath=renderer;
    }).finally(()=>{pending=undefined;});
  }
}
