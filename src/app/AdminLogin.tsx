import {appName} from '../../shared/routes';
import {powerSaving} from './power';
import {TextInput} from '../components/controls';
import {tr} from '../locales/i18n';
import { useRef, useState } from 'react';
import { createRoot } from 'react-dom/client';
import { Field, FieldError, FieldLabel } from '@ui-sdk/react/field';
import { GlassActionButton } from '../components/liquid-glass/glass-action-button';
import { GlassInputError } from '../components/liquid-glass/glass-input';
import { authenticate, type AccountRole } from './access';
import '../components/board-glass.css';

const InputError=powerSaving ? FieldError : GlassInputError;

type Enter = (role:AccountRole)=>Promise<void>;

function Login({enter}:{enter:Enter}){
  const form=useRef<HTMLFormElement>(null);
  const signedIn=useRef<AccountRole>(null);
  const [error,setError]=useState('');

  const [pending,setPending]=useState(false);
  const failed=(err:unknown)=>setError(err instanceof TypeError?tr("请联网后重试"):err instanceof Error?err.message:tr("登录失败，请重试"));
  async function signIn(){
    const values=new FormData(form.current!);
    setError('');
    signedIn.current=await authenticate(String(values.get('username')),String(values.get('password')));
  }

  return (
    <form ref={form} className="login-form" method="post" onSubmit={async event=>{
      event.preventDefault();
      if(!powerSaving || pending)return;
      setPending(true);
      try{await signIn();if(signedIn.current)await enter(signedIn.current);}
      catch(error){failed(error);}
      finally{setPending(false);}
    }}>
      <header className="login-heading">
        <div className="login-brand">
          <img src="./nib.svg" alt="" width="26" height="26"/>
          <span lang="en">{appName}</span>
        </div>
        <h1>{tr("旧版账户登录")}</h1>
      </header>
      <Field name="username" className="relative">
        <FieldLabel>{tr("帐号")}</FieldLabel>
        <TextInput size="lg" type="text" autoComplete="username" autoCapitalize="none" spellCheck={false}
          required maxLength={128} placeholder={tr("输入帐号")} clearLabel={tr("清除帐号")} onValueChange={()=>setError('')} className="w-full"/>
        <InputError match="valueMissing">{tr("请输入帐号")}</InputError>
      </Field>
      <Field name="password" className="relative">
        <FieldLabel>{tr("密码")}</FieldLabel>
        <TextInput size="lg" type="password" autoComplete="current-password"
          required maxLength={128} placeholder={tr("输入密码")} clearLabel={tr("清除密码")} onValueChange={()=>setError('')} className="w-full"/>
        <InputError match="valueMissing">{tr("请输入密码")}</InputError>
      </Field>
      <div className="login-actions">
        {powerSaving ? <button type="submit" disabled={pending} className="plain-button bg-[#174e9b] text-white">
          {tr(pending?'登录中':'登录')}
        </button> : <GlassActionButton
          type="submit"
          size="lg"
          material="tinted"
          className="bg-[#174e9b] text-white"
          aria-label={tr("登录")}
          pendingLabel={tr("登录中")}
          successLabel={tr("已登录")}
          onClickCapture={event=>{
            // Let the browser focus and report invalid fields before starting the glass action.
            if(event.currentTarget.form?.matches(':invalid'))event.stopPropagation();
          }}
          onAction={signIn}
          onActionError={failed}
          sweep={{from:'center',change:()=>signedIn.current && enter(signedIn.current)}}
        >{tr("登录")}</GlassActionButton>}
        <p className="login-error" role="alert">{error}</p>
      </div>
    </form>
  );
}

export function mountLogin(host:HTMLElement,enter:Enter){
  const root=createRoot(host);
  root.render(<Login enter={enter}/>);
  return {destroy:()=>root.unmount()};
}
