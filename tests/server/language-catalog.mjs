import assert from 'node:assert/strict';
import {readdirSync} from 'node:fs';
import {translateFrom} from '../../shared/language.ts';
import tutor from '../../shared/assistant-messages.ts';
import {messages} from '../../src/locales/messages.ts';
import {initializeWorkerLanguage,tr,translate} from '../../src/locales/i18n.ts';

// Load each source separately so an overwritten key cannot hide in the merged table.
const folder = new URL('../../src/locales/messages/', import.meta.url);
const owners = new Map();
const slots = text => (text.match(/\{\d+\}/g) ?? []).sort();
function check(owner, table) {
  for (const [source, pair] of Object.entries(table)) {
    assert(!owners.has(source), source+' belongs to both '+owners.get(source)+' and '+owner);
    owners.set(source, owner);
    assert.deepEqual(messages[source], pair, owner+' missing from the browser catalog');
    assert.equal(pair.length, 2, source);
    for (const text of pair) {
      assert(text.trim(), source);
      assert.deepEqual(slots(text), slots(source), source+' changed its placeholders');
    }
    assert.equal(translate('zh-Hans', source), source);
    assert.equal(translate('zh-Hant', source), pair[0]);
    assert.equal(translate('en', source), pair[1]);
  }
}
check('shared assistant responses', tutor);
for (const name of readdirSync(folder).filter(name=>name.endsWith('.ts')).sort()) {
  check(name, (await import(new URL(name, folder))).default);
}
assert.equal(Object.keys(messages).length, owners.size);

initializeWorkerLanguage('zh-Hant');
assert.equal(tr('正在导入 {0}/{1} · {2}', 2, 5, 'File.pdf'), '正在匯入 2/5 · File.pdf');
assert.equal(translateFrom(tutor, 'en', '预览修改'), 'Proposed change');
assert.equal(tr('预览修改'), '預覽修改');
initializeWorkerLanguage('en');
assert.equal(tr('第 {0} 页', 3), 'Page 3');
assert.equal(translateFrom(tutor, 'zh-Hans', '预览修改'), '预览修改');
assert.equal(tr('toString'), 'toString');
assert.equal(tr('unmapped {0}', 42), 'unmapped 42');
assert.equal(tr('删除对话 '), 'Delete conversation ');
console.log(owners.size+' unique messages with matching translations and placeholders');
