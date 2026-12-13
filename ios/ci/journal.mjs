// Node 22.18+ strips TypeScript types. Never load a web runtime on the device.
import {readFileSync, writeFileSync} from 'node:fs';
import {releaseNotes, releasePrefix, newestRelease} from '../../src/releases.ts';
import {journalMessages} from '../../src/locales/journal.ts';

const url = new URL('../MilesWrite/JournalReleases.json', import.meta.url);
const items = releaseNotes().map(item => {
  const key = item.id.slice(releasePrefix.length);
  const [traditional, english] = journalMessages[key] ?? [];
  if (!traditional || !english) throw Error('Missing journal translation for ' + key);
  return {...item, traditional, english};
});
if (new Set(items.map(x => x.id)).size !== items.length) throw Error('Duplicate journal entry');
const text = JSON.stringify({newestRelease, items}, null, 2) + '\n';
if (process.argv.includes('--check')) {
  if (readFileSync(url, 'utf8') !== text) throw Error('Run node ios/ci/journal.mjs and commit JournalReleases.json');
} else {
  writeFileSync(url, text);
}
console.log(newestRelease, items.length, 'release blocks in three languages');
