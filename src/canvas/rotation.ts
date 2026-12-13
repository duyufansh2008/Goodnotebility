import type {Box} from '../ink/ink';

export type Rotatable={x:number;y:number;rotation?:number};

export function rotatePoint(origin:Rotatable,x:number,y:number,angle=origin.rotation??0){
  if(!angle)return {x,y};
  const dx=x-origin.x,dy=y-origin.y,c=Math.cos(angle),s=Math.sin(angle);
  return {x:origin.x+dx*c-dy*s,y:origin.y+dx*s+dy*c};
}

export function rotatedBounds(origin:Rotatable,rect:Box):Box{
  if(!origin.rotation)return rect;
  const points=[rotatePoint(origin,rect.x,rect.y),rotatePoint(origin,rect.right,rect.y),
    rotatePoint(origin,rect.right,rect.bottom),rotatePoint(origin,rect.x,rect.bottom)];
  return {x:Math.min(...points.map(p=>p.x)),y:Math.min(...points.map(p=>p.y)),
    right:Math.max(...points.map(p=>p.x)),bottom:Math.max(...points.map(p=>p.y))};
}

export function rotateCanvas(ctx:Pick<CanvasRenderingContext2D,'translate'|'rotate'>,origin:Rotatable){
  if(!origin.rotation)return;
  ctx.translate(origin.x,origin.y);ctx.rotate(origin.rotation);ctx.translate(-origin.x,-origin.y);
}
