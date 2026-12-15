// The Swift check generates anonymous fixtures. Exercise the actual receiver
// with a memory-only sink so this job doesn't need a database or network.
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import {openDiagnostics} from '../../server/ios-diagnostics.mjs';

const rows=[];
const receiver=openDiagnostics({
  exec(){},
  prepare(sql){
    return {get:()=>({n:rows.length}),run:(_id,_at,json)=>{
      if(sql.startsWith('INSERT'))rows.push(JSON.parse(json));
    }};
  }
});
try {
  const reports=JSON.parse(readFileSync(process.argv[2],'utf8'));
  assert.deepEqual(reports.map(r=>r.schema),[2,1]);
  for(const report of reports) {
    const bytes=Buffer.byteLength(JSON.stringify(report));
    await receiver.submit({method:'POST',headers:{'x-real-ip':'local','content-length':String(bytes)}},async()=>report);
  }
  assert.deepEqual(rows,reports);
  console.log('Both Swift diagnostic formats passed the server validator.');
} finally {receiver.close();}
