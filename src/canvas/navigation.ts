import type {Camera} from '../ink/ink';

type XY = {x: number; y: number};
type Contacts = ReadonlyMap<number, XY>;
type Pinch = {move(a: XY, b: XY): void; end(commit: boolean): void};

function pair(touches: Contacts) {
  const [a, b] = touches.values();
  if (!a) return;
  if (!b) return {pos: a, distance: 0};
  const pos = {x: (a.x + b.x) / 2, y: (a.y + b.y) / 2};
  return {pos, distance: Math.max(1, Math.hypot(a.x - b.x, a.y - b.y))};
}

function worldPoints(touches: Contacts, {x, y, zoom}: Camera) {
  return [...touches.values()].map(p => ({x: x + p.x / zoom, y: y + p.y / zoom}));
}

// Both renderers arbitrate file gestures, page turns and camera motion here.
// Drawing owns contact filtering, pen priority and scheduling frames.
export class Navigation {
  onFilePinch?: (a: XY, b: XY) => Pinch | undefined;
  onPageSwipe?: (point: XY) => ((step: number) => void) | undefined;
  private origin?: {pos: XY; distance: number; camera: Camera};
  private pinch?: Pinch;
  private swipe?: {turn: (step: number) => void; dx: number};

  get active() { return !!this.origin; }

  finish(commit: boolean) {
    this.pinch?.end(commit);
    this.pinch = undefined;
    this.swipe = undefined;
    this.origin = undefined;
  }

  start(touches: Contacts, camera: Camera, options: {allowSwipe: boolean; allowPinch: boolean}) {
    const previous = this.swipe;
    const wasPinching = !!this.origin?.distance;
    this.finish(true);
    const next = pair(touches);
    if (!next && previous && Math.abs(previous.dx) >= 42) previous.turn(previous.dx < 0 ? 1 : -1);
    if (next && !next.distance && options.allowSwipe && !wasPinching && this.onPageSwipe) {
      const turn = this.onPageSwipe(worldPoints(touches, camera)[0]);
      if (turn) this.swipe = {turn, dx: 0};
    }
    if (next?.distance && options.allowPinch && this.onFilePinch) {
      const [a, b] = worldPoints(touches, camera);
      this.pinch = this.onFilePinch(a, b);
    }
    if (next) this.origin = {...next, camera: {...camera}};
    return {single: next && !next.distance ? next.pos : undefined, settle: !next || !!this.pinch};
  }

  move(touches: Contacts, camera: Camera) {
    const next = pair(touches), start = this.origin;
    if (!start || !next) return;
    if (this.pinch) {
      const [a, b] = worldPoints(touches, camera);
      if (b) this.pinch.move(a, b);
      return;
    }
    const dx = next.pos.x - start.pos.x, dy = next.pos.y - start.pos.y;
    if (this.swipe) {
      if (Math.hypot(dx, dy) < 6 || Math.abs(dx) > Math.abs(dy) * 1.35) {
        this.swipe.dx = dx;
        return;
      }
      this.swipe = undefined;
    }
    const zoom = start.distance
      ? Math.max(0.125, Math.min(8, start.camera.zoom * next.distance / start.distance))
      : start.camera.zoom;
    // Keep the initial world-space anchor under the current contact midpoint.
    const scale = zoom / start.camera.zoom;
    const x = start.camera.x + (start.pos.x * scale - next.pos.x) / zoom;
    const y = start.camera.y + (start.pos.y * scale - next.pos.y) / zoom;
    if (x === camera.x && y === camera.y && zoom === camera.zoom) return;
    return {camera: {x, y, zoom}, cancelPress: !!start.distance || Math.hypot(dx, dy) >= 4};
  }
}
