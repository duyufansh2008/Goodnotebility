import { readBoardFile, boardFile } from '../../src/storage/board-file.ts'
import { strict as assert } from 'node:assert'
import { readFileSync } from "node:fs"
const file = new Blob([readFileSync(process.argv[2])])
const result = await readBoardFile(file)
assert.equal(result.items.length,3)
assert.equal(result.items[0].tool,'text')
assert.equal((result.items[0] as any).text,'几何 $x$')
assert.deepEqual((result.items[1] as any).rows,[['A','2'],['B','3']])
assert.equal((result.items[2] as any).points.length,3)
assert.deepEqual(result.view?.camera,{x:-100,y:55,zoom:2})
const rt=await readBoardFile(boardFile(result.items,result.view!))
assert.deepEqual(rt,result)
console.log('Swift fixture -> current web validator -> web boardFile -> readBoardFile passed: 3 items, exact data and view match')
