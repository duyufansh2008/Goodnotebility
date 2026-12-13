import {powerSaving} from '../app/power';
import * as renderer from './glass-renderer';

// Keep paper navigation on requestAnimationFrame. Without controls registered
// cameraFrame never opens the glass engine. Do not retain document pages,
// register observers or send any frame work to the optical renderer.
if(!powerSaving)renderer.observeGlassStyle();
export {cameraFrame} from './glass-renderer';
const skip=()=>{};
const plain=()=>({update:skip,destroy:skip});
export const glass:typeof renderer.glass=powerSaving ? plain : renderer.glass;
export const glassPage:typeof renderer.glassPage=powerSaving ? plain : renderer.glassPage;
export const deferGlassDuringIntro=powerSaving ? ()=>skip : renderer.deferGlassDuringIntro;
export const prepareGlass=powerSaving ? skip : renderer.prepareGlass;
export const warmGlass=powerSaving ? skip : renderer.warmGlass;
export const releaseGlass=powerSaving ? skip : renderer.releaseGlass;
export const paperPainted=powerSaving ? skip : renderer.paperPainted;
export const navigationPainted=powerSaving ? skip : renderer.navigationPainted;
