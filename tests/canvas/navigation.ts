import assert from 'node:assert/strict';
import {Navigation} from '../../src/canvas/navigation';

const camera = {x: 10, y: 20, zoom: 2};
const nav = new Navigation();
const options = {allowPinch: true, allowSwipe: true};
const contacts = (...xs: number[]) => new Map(xs.map((x,i) => [i, {x,y:20}]));
nav.start(contacts(40), camera, options);
assert.equal(nav.move(contacts(43), camera)?.cancelPress, false);
assert.deepEqual(nav.move(contacts(60), camera), {camera:{x:0,y:20,zoom:2},cancelPress:true});
nav.start(contacts(20,60), camera, options);
assert.deepEqual(nav.move(contacts(0,80), camera)?.camera, {x:20,y:25,zoom:4});
assert.equal(nav.move(contacts(0,240), camera)?.camera.zoom, 8);

const steps: number[] = [];
nav.onPageSwipe = () => step => steps.push(step);
nav.start(contacts(80), camera, options);
assert.ok(nav.move(contacts(10), camera), 'Lifting one finger after pinch must not turn the page');
nav.start(contacts(), camera, options);
nav.start(contacts(80), camera, options);
assert.equal(nav.move(contacts(10), camera), undefined);
nav.start(contacts(), camera, options);
assert.deepEqual(steps, [1]);

let ended: boolean | undefined;
nav.onFilePinch = (a, b) => {
  assert.deepEqual([a,b], [{x:20,y:30},{x:40,y:30}]);
  return {move() {}, end(commit) { ended = commit; }};
};
assert.equal(nav.start(contacts(20,60), camera, options).settle, true);
assert.equal(nav.move(contacts(0,80), camera), undefined);
nav.finish(false);
assert.equal(ended, false);
assert.equal(nav.active, false);
console.log('Zoom anchor, page swipe, press threshold and file pinch cancellation passed');
