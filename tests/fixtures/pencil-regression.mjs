import assert from 'node:assert/strict';

export async function checkPencil(page, rows) {
  const initial=(await rows()).length;
  const shadow=page.locator('.barrel-shadow');
  await page.evaluate(()=>{
    document.querySelector('canvas.paper').dispatchEvent(new PointerEvent('pointerover',{
      bubbles:true,pointerId:700,pointerType:'pen',clientX:450,clientY:350,buttons:0,tiltX:35
    }));
  });
  assert.ok(await shadow.isVisible(),'a hovering pen must project a visible barrel');
  const firstAngle=await shadow.evaluate(el=>getComputedStyle(el).transform);
  await page.evaluate(()=>document.querySelector('canvas.paper').dispatchEvent(new PointerEvent('pointermove',{
    bubbles:true,pointerId:700,pointerType:'pen',clientX:450,clientY:350,tiltY:45
  })));
  assert.notEqual(await shadow.evaluate(el=>getComputedStyle(el).transform),firstAngle);
  await page.evaluate(()=>{
    const c=document.querySelector('canvas.paper');
    const dispatch=(type,x,y,extra={},target=c)=>{
      const e=new PointerEvent(type,{bubbles:true,button:0,buttons:type==='pointerup'?0:1,pointerId:811,
        pointerType:'pen',clientX:x,clientY:y,pressure:type==='pointerup'?0:.45,...extra});target.dispatchEvent(e);
    };
    const previous=c.setPointerCapture;
    c.setPointerCapture=()=>{throw new DOMException('Inactive pointer','NotFoundError');};
    for(let i=0;i<64;i++){
      const x=60+(i%16)*35,y=420+Math.floor(i/16)*38;
      dispatch('pointerdown',x,y);
      if(i%3===0)dispatch('lostpointercapture',x,y);
      dispatch('pointermove',x+5,y);
      // Omit one end packet, and deliver half the other releases outside the canvas.
      if(i!==16)dispatch('pointerup',x+7,y,{},i%2===0?window:c);
    }
    // Contact movement can be the first packet delivered to the canvas.
    dispatch('pointermove',640,405);dispatch('pointerup',649,405);
    c.setPointerCapture=previous;
  });
  await page.waitForFunction(()=>document.querySelector('.saved').textContent==='已存本机');
  const burst=(await rows()).filter(s=>s.points[0].y>=405);
  assert.equal((await rows()).length-initial,65,'64 rapid contacts plus recovered move');
  for(let i=0;i<64;i++){
    const x=60+(i%16)*35,y=420+Math.floor(i/16)*38;
    assert.ok(burst.some(s=>s.points[0].x===x && s.points[0].y===y && s.points.length>1),'missing stroke '+i);
  }
  await page.evaluate(()=>window.paperSettled());
  await page.evaluate(()=>{
    const c=document.querySelector('canvas.paper');
    const touch=(type,id,x,clientY=615)=>{
      const e=new Event(type,{bubbles:true,cancelable:true});
      Object.defineProperty(e,'changedTouches',{value:[{identifier:id,touchType:'stylus',clientX:x,clientY,
        altitudeAngle:.55,azimuthAngle:1.2,force:type==='touchend'?0:.66}]});c.dispatchEvent(e);
    };
    const ptr=(type,id,x)=>c.dispatchEvent(new PointerEvent(type,{bubbles:true,pointerType:'pen',pointerId:id,
      clientX:x,clientY:615,button:0,buttons:type==='pointerup'?0:1,pressure:type==='pointerup'?0:.7}));
    touch('touchstart',1,80);touch('touchmove',1,88);touch('touchend',1,96);
    ptr('pointerdown',821,150);touch('touchstart',2,150);ptr('pointermove',821,155);
    touch('touchend',2,165);ptr('pointerup',821,165);
    touch('touchstart',3,230);ptr('pointerdown',822,230);ptr('pointermove',822,235);
    ptr('pointerup',822,245);touch('touchend',3,245);
  });
  await page.waitForFunction(()=>document.querySelector('.saved').textContent==='已存本机');
  const touchRows=(await rows()).filter(s=>s.points[0].y===615);
  assert.equal(touchRows.length,3,'one stroke for Touch alone and each mixed event order');
  assert.deepEqual(touchRows.map(s=>s.points.at(-1).x),[96,165,245]);
  await page.evaluate(()=>{
    const canvas=document.querySelector('canvas.paper');
    const start=performance.now();
    const event=(type,x,t)=>{
      const packet=new PointerEvent(type,{bubbles:true,pointerType:'pen',pointerId:918,
        buttons:type==='pointerup'?0:1,button:0,pressure:.58,clientX:x,clientY:578});
      Object.defineProperty(packet,'timeStamp',{value:start+t});
      return packet;
    };
    canvas.dispatchEvent(event('pointerdown',110,0));
    const move=event('pointermove',154,5);
    Object.defineProperty(move,'getCoalescedEvents',{value:()=>[event('pointermove',121,1),event('pointermove',133,2)]});
    canvas.dispatchEvent(move);
    window.dispatchEvent(event('pointerup',170,7));
  });
  await page.waitForFunction(()=>document.querySelector('.saved').textContent==='已存本机');
  const coalesced=(await rows()).find(s=>s.points[0].y===578);
  assert.deepEqual(coalesced.points.map(p=>p.x),[110,121,133,154,170]);
  await page.evaluate(()=>window.paperSettled());
  const dots=await page.locator('canvas.paper').evaluate(c=>{
    const d=window.paperPixels(c),r=c.width/c.clientWidth;
    return Array.from({length:64},(_,i)=>d.getImageData((60+i%16*35)*r,(420+Math.floor(i/16)*38)*r,1,1).data[3]);
  });
  assert.ok(dots.every(a=>a>0),'all rapid starts must be visible');
}
