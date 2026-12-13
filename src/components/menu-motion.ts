// GlassMenu's grow path from Liquid Glass UI (MIT, public/liquid-glass-LICENSE.txt).
import { MENU, clamp, getGlassEngine, lerp, smooth, stepSpring } from '../vendor/liquid-glass/engine';

export function menuMotion(surface:HTMLElement,list:HTMLElement,skin:HTMLElement,trigger:HTMLElement,park:()=>void) {
  const engine=getGlassEngine();
  const spring={x:0,v:0}, reduced=matchMedia('(prefers-reduced-motion: reduce)');
  const edge={x:0,v:0},size={x:0,v:0},edgeAcross={x:0,v:0},sizeAcross={x:0,v:0};
  const shape=[
    [edge,MENU.reach,MENU.reachBounce],
    [size,MENU.size,MENU.sizeBounce],
    [edgeAcross,MENU.reachAcross,MENU.reachAcrossBounce],
    [sizeAcross,MENU.sizeAcross,MENU.sizeAcrossBounce],
  ] as const;
  let from=trigger.getBoundingClientRect(),to=surface.getBoundingClientRect();
  let goal=0,reveal=0,frame=0,last=0,disposed=false;
  let firstFrame=false;
  let stopDrive:(()=>void)|undefined;
  function paint(){
    const p=spring.x,t=clamp(p);
    const yApart=to.top>=from.bottom-.5 || to.bottom<=from.top+.5;
    const xApart=to.left>=from.right-.5 || to.right<=from.left+.5;
    const dx=(to.left+to.width/2)-(from.left+from.width/2),dy=(to.top+to.height/2)-(from.top+from.height/2);
    const vertical=xApart===yApart ? Math.abs(dy)/to.height>=Math.abs(dx)/to.width : yApart;
    // Follow the upstream grow path, using the positioned Svelte menu's own box.
    function axis(start:number,end:number,initialSize:number,finalSize:number,e:number,s:number){
      const startCenter=start+initialSize/2,endCenter=end+finalSize/2;
      const delta=(finalSize-initialSize)/2;
      const weight=clamp(Math.abs(endCenter-startCenter)/Math.max(Math.abs(delta),1));
      const progress=lerp(e,s,weight);
      const half=Math.max(initialSize/2+delta*progress,.5);
      const center=lerp(startCenter,endCenter,e)+weight*Math.sign(endCenter-startCenter)*delta*(e-progress);
      return {start:center-half-end,size:half*2};
    }
    const horizontal=axis(from.left,to.left,from.width,to.width,vertical?edgeAcross.x:edge.x,vertical?sizeAcross.x:size.x);
    const upright=axis(from.top,to.top,from.height,to.height,vertical?edge.x:edgeAcross.x,vertical?size.x:sizeAcross.x);
    const {start:x,size:w}=horizontal,{start:y,size:h}=upright;
    const half=Math.min(w,h)/2,own=lerp(Math.min(from.width,from.height)/2,Math.min(24,half),t);
    const round=Math.min(half,Math.max(own,2*MENU.round*half));
    const radius=Math.min(half,lerp(round,own,smooth(MENU.roundFrom,MENU.roundUntil,t)));
    skin.style.transform=`translate(${x}px,${y}px)`;
    skin.style.width=w+'px';skin.style.height=h+'px';skin.style.borderRadius=radius+'px';
    skin.style.opacity=String(smooth(0,.04,t));
    const card=smooth(MENU.frostFrom,MENU.frostTo,t);
    skin.style.setProperty('--menu-card',String(card));
    skin.style.setProperty('--menu-shadow',String(.105*card));
    skin.style.setProperty('--menu-unit',String(from.height/120));
    skin.toggleAttribute('data-card',card>=1);
    skin.dispatchEvent(new Event('glassgeometry'));
    const away=smooth(MENU.labelFrom,MENU.labelTo,t);
    trigger.style.setProperty('--menu-label',String(1-away));
    trigger.style.setProperty('--menu-label-blur',MENU.labelBlur*away+'px');
    list.style.opacity=String(reveal);
    const blur=MENU.contentBlur*(1-reveal);
    list.style.filter=reveal>0 && blur*devicePixelRatio>=2?'blur('+blur+'px)':'';
    list.style.clipPath=shape.every(([axis])=>axis.x===1)?'':`inset(${y}px ${to.width-x-w}px ${to.height-y-h}px ${x}px round ${radius}px)`;
    surface.dataset.landed=String(goal===1 && p===1 && shape.every(([axis])=>axis.x===1));
  }
  function measure(){
    if(disposed)return;
    from=trigger.getBoundingClientRect();to=surface.getBoundingClientRect();paint();
  }
  const observer=new ResizeObserver(measure);
  observer.observe(surface);observer.observe(trigger);
  window.addEventListener('resize',measure);
  function advance(){
    const now=performance.now();
    if(firstFrame && !reduced.matches){firstFrame=false;last=now;paint();return true;}
    const dt=Math.min(.25,Math.max(0,(now-last)/1000));
    last=now;
    let moving=false;
    if(reduced.matches){
      spring.x=goal;spring.v=0;
      for(const [axis] of shape){axis.x=goal;axis.v=0;}
    }else{
      const optics={omega:2*Math.PI/(goal?MENU.open:MENU.close),zeta:1-(goal?MENU.openBounce:MENU.closeBounce)};
      moving=stepSpring(spring,goal,optics,dt);
      for(const [axis,period,bounce] of shape)
        moving=stepSpring(axis,goal,goal?{omega:2*Math.PI/period,zeta:1-bounce}:optics,dt) || moving;
    }
    const follows=smooth(MENU.contentFrom,MENU.contentTo,clamp(spring.x));
    reveal=goal || reduced.matches?follows:Math.min(follows,Math.max(0,reveal-dt/MENU.closeFade));
    if(!goal && spring.x<=.012 && Math.abs(spring.v)<=.15){
      spring.x=spring.v=reveal=0;
      for(const [axis] of shape)axis.x=axis.v=0;
      moving=false;
    }
    paint();
    if(!moving){stopDrive=undefined;if(!goal)park();}
    return moving;
  }
  function tick(){
    frame=0;
    if(advance())frame=requestAnimationFrame(tick);
  }
  return {
    target(open:boolean){
      firstFrame=open && spring.x===0 && spring.v===0;goal=Number(open);measure();last=performance.now();
      if(engine)stopDrive??=engine.drive(advance);
      else if(!frame)frame=requestAnimationFrame(tick);
    },
    dispose(){
      disposed=true;stopDrive?.();cancelAnimationFrame(frame);observer.disconnect();window.removeEventListener('resize',measure);
      trigger.style.removeProperty('--menu-label');trigger.style.removeProperty('--menu-label-blur');
    }
  };
}
