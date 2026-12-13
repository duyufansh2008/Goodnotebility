import assert from 'node:assert/strict';
import {boardFile,readBoardFile,type BoardView} from '../../src/storage/board-file';
const view:BoardView={tool:'text',angle:0,sizes:{text:20,marker:12,eraser:16,pencil:3},
  colors:{text:'#223344',pencil:'#222222',marker:'#dddd00'},camera:{x:30,y:20,zoom:1.25},selectedPdf:''};
const items=Array.from({length:100},(_,i)=>({tool:'text' as const,id:'t'+i,x:i,y:0,width:280,size:18,color:'#223344',text:'文'.repeat(16000)}));
const file=boardFile(items,view);
assert.equal(await file.slice(0,13).text(),'MilesWrite/5\n');
assert.deepEqual(await readBoardFile(file),{items,view});
await assert.rejects(readBoardFile(file.slice(0,-1)));
const legacy=boardFile(items.slice(0,1),view);
assert.equal(JSON.parse(await legacy.text()).version,2);
assert.deepEqual(await readBoardFile(legacy),{items:items.slice(0,1),view});
console.log('Single-file segmented backup, truncation and JSON compatibility passed');
