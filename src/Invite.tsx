import { createRoot } from 'react-dom/client';
import { useState, type FormEvent } from 'react';
import { Field, FieldLabel } from '@ui-sdk/react/field';
import { GlassInput } from './components/liquid-glass/glass-input';
import { GlassButton } from './components/liquid-glass/glass-button';
import { authenticate, type Role } from './access';
import './board-glass.css';

function Invite({enter}:{enter:(role:Role)=>void}){
  const [code,setCode]=useState(''),[error,setError]=useState(''),[pending,setPending]=useState(false);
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
    <Field name="invite">
      <FieldLabel>邀请码</FieldLabel>
      <GlassInput type="password" autoComplete="current-password" placeholder="输入邀请码" required maxLength={128}
        clearable={false} aria-describedby="invite-error" aria-invalid={!!error} value={code}
        onValueChange={value=>{setCode(value);setError('');}} className="w-full"/>
    </Field>
    <GlassButton type="submit" material="tinted" size="lg" disabled={pending} className="invite-submit bg-[#245c93] text-white">{pending?'验证中…':'进入画布'}</GlassButton>
    <p id="invite-error" role="alert">{error}</p>
  </form>;
}
export function inviteForm(host:HTMLElement,enter:(role:Role)=>void){
  const root=createRoot(host);root.render(<Invite enter={enter}/>);return {destroy:()=>root.unmount()};
}
