// Offline checks for synthetic tutor replies. Never import production history.
import {readFileSync} from 'node:fs';
import {pathToFileURL} from 'node:url';
export const cases=JSON.parse(readFileSync(new URL('../tests/fixtures/tutor-cases.json',import.meta.url)));
export function score(results){
  const byId=new Map(results.map(item=>[item.id,item]));
  if(byId.size!==results.length || results.some(item=>!cases.some(c=>c.id===item.id)))
    throw Error('Duplicate or unrecognized case ID');
  const totals={},failed=[],missing=[],latency=[],requests=[];
  function check(category,pass,id){
    const tally=totals[category]??={passed:0,total:0};
    tally.total++;
    if(pass)tally.passed++;else failed.push(id);
  }
  for(const c of cases){
    const r=byId.get(c.id);
    if(!r){missing.push(c.id);continue;}
    if(typeof r.answer!=='string')throw Error('Missing answer for '+c.id);
    const text=r.answer.trim();
    const rows=[...text.matchAll(/\[\[row:(\d+)\]\]/g)];
    if('row' in c)check('firstError',!!text && (c.row===null?!rows.length:
      rows.length===1 && rows[0].index===0 && Number(rows[0][1])===c.row),c.id);
    if(c.clarify)check('clarification',!rows.length && new RegExp(c.clarify,'iu').test(text),c.id);
    if(c.leak)check('hintWithoutSolution',new RegExp(c.must,'iu').test(text) && !new RegExp(c.leak,'iu').test(text),c.id);
    if(c.sources){
      const cited=new Set(Array.from(text.matchAll(/\[\[cite:(\d+:\d+)\]\]/g),m=>m[1]));
      check('exactSources',c.sources.length===cited.size && c.sources.every(s=>cited.has(s)),c.id);
    }
    if(Number.isFinite(r.firstTextMS) && r.firstTextMS>=0)latency.push(r.firstTextMS);
    if(Number.isSafeInteger(r.requests) && r.requests>0)requests.push(r.requests);
  }
  const mean=values=>values.length?values.reduce((a,b)=>a+b,0)/values.length:null;
  return {totals,failed,missing,meanFirstTextMS:mean(latency),meanRequests:mean(requests)};
}
if(process.argv[1] && import.meta.url===pathToFileURL(process.argv[1]).href){
  const report=score(JSON.parse(readFileSync(process.argv[2],'utf8')));
  console.log(JSON.stringify(report,null,2));
  if(report.failed.length || report.missing.length)process.exitCode=1;
}
