export const mathDelimiters=[
  {left:'$$',right:'$$',display:true},
  {left:'\\[',right:'\\]',display:true},
  {left:'\\(',right:'\\)',display:false},
  {left:'$',right:'$',display:false}
];

export const safeMath={trust:false,strict:'ignore',maxExpand:200,maxSize:16} as const;

export function* mathSpans(source:string) {
  if(!/[\\$]/.test(source))return;
  const ends=mathDelimiters.map(d=>source.lastIndexOf(d.right));
  let consumed=0;
  for(const m of source.matchAll(/\\[\\$[(]|\$\$?/g)){
    const start=m.index, left=m[0];
    if(start<consumed)continue;
    const index=mathDelimiters.findIndex(d=>d.left===left);
    if(index<0 || ends[index]<=start)continue;
    const delimiter=mathDelimiters[index];
    const from=start+left.length, dollar=left==='$';
    if(dollar && /\s/.test(source[from]??''))continue;
    let depth=0;
    for(let i=from;i<source.length;i++){
      const ch=source[i];
      if(dollar && (ch==='\n' || source.startsWith('$$',i)))break;
      if(depth===0 && source.startsWith(delimiter.right,i)){
        // The single-dollar form follows the usual Markdown currency rules.
        if(i>from && (!dollar || !/\s/.test(source[i-1]) && !/\d/.test(source[i+1]??''))){
          consumed=i+delimiter.right.length;
          yield {start,end:consumed,tex:source.slice(from,i),display:delimiter.display};
        }
        break;
      }
      if(ch==='\\')i++;
      else if(ch==='{')depth++;
      else if(ch==='}')depth=Math.max(0,depth-1);
    }
  }
}
