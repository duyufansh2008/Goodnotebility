import { createRoot } from 'react-dom/client';
import { useLayoutEffect, useRef, useState, type FormEvent } from 'react';
import { Field, FieldLabel } from '@ui-sdk/react/field';
import { GlassInput, GlassInputError } from './components/liquid-glass/glass-input';
import { followGlass } from './components/liquid-glass/glass-layer';
import { GlassButton } from './components/liquid-glass/glass-button';
import { authenticate, type Role } from './access';
import './board-glass.css';

function Invite({enter}:{enter:(role:Role)=>void}){
  const [code,setCode]=useState(''),[error,setError]=useState(''),[pending,setPending]=useState(false);
  const [missing,setMissing]=useState(false),[invalid,setInvalid]=useState(false);
  const submitSlot=useRef<HTMLDivElement>(null);
  useLayoutEffect(()=>{if(submitSlot.current)followGlass(submitSlot.current);},[missing,invalid]);
  async function submit(e:FormEvent){
    e.preventDefault();if(pending)return;
    setPending(true);setError('');
    try{const role=await authenticate(code);if(role)enter(role);}
    catch(err){setError(err instanceof TypeError?'请联网验证邀请码':(err as Error).message);}
    finally{setPending(false);}
  }
  return <form className="invite-form" onSubmit={submit}>
    <img className="invite-nib" src="./nib.svg" alt="" width="44" height="44"/>
    <h1>手写画布</h1>
    <div className="invite-row">
      <div className="invite-field">
        <div aria-hidden="true" className="invite-grid">{Array.from({length:65},(_,i)=>{
          const fade=1-Math.hypot((i%13-6)/7,(Math.floor(i/13)-2)/3);
          return <i key={i} style={{opacity:Math.max(0,Math.min(1,fade*2))}}/>;
        })}</div>
        <Field name="invite" invalid={error?true:undefined} className="relative">
          <FieldLabel>邀请码</FieldLabel>
          <GlassInput size="lg" type="password" autoComplete="current-password" placeholder="输入邀请码" required maxLength={128}
            clearLabel="清除邀请码" value={code} onValueChange={value=>{setCode(value);setError('');}} className="w-full"/>
          <div className="absolute inset-x-0 top-full mt-2">
            <GlassInputError match="valueMissing" onShownChange={setMissing}>请输入邀请码</GlassInputError>
            <GlassInputError match={!!error} onShownChange={setInvalid}><span role="alert">{error}</span></GlassInputError>
          </div>
        </Field>
      </div>
      <div ref={submitSlot} className={'invite-submit-slot'+(missing || invalid?' with-error':'')}>
        <GlassButton type="submit" material="tinted" size="lg" disabled={pending} className="invite-submit bg-[#007AFF] text-white">{pending?'验证中…':'进入画布'}</GlassButton>
      </div>
    </div>
  </form>;
}
export function inviteForm(host:HTMLElement,enter:(role:Role)=>void){
  const root=createRoot(host);root.render(<Invite enter={enter}/>);return {destroy:()=>root.unmount()};
}
