import {language,tr} from './i18n';
import {useState} from 'react';
import {createRoot} from 'react-dom/client';
import {GlassButton} from './components/liquid-glass/glass-button';
import {googleLogin} from './access';
import {policies} from './policies';
import './board-glass.css';

function Login({initial}:{initial:string}){
  const [error,setError]=useState(initial),[pending,setPending]=useState(false);
  async function signIn(){
    setPending(true);setError('');
    try{await googleLogin('login');}catch{setError(tr('无法连接 Google，请联网后重试'));setPending(false);}
  }
  return <div className="login-form"><header className="login-heading">
    <div className="login-brand"><img src="./nib.svg" alt="" width="26" height="26"/><span lang="en">Miles Write</span></div>
    <h1>{tr('打开你的画板')}</h1></header>
    <p className="login-copy">{tr('登录后即可书写。你可以随时开启 Google Drive 同步。')}</p>
    <GlassButton size="lg" material="tinted" className="bg-[#174e9b] text-white" disabled={pending} onClick={signIn}>
      {pending?tr('正在前往 Google…'):tr('使用 Google 账户登录')}
    </GlassButton>{error && <p className="login-error" role="alert">{error}</p>}
    <nav className="policy-links">{policies.map(policy=><a key={policy.path} href={policy.path}>{policy.copy[language].title}</a>)}</nav>
  </div>;
}
export function mountLogin(host:HTMLElement,initial=''){
  const root=createRoot(host);root.render(<Login initial={initial}/>);return {destroy:()=>root.unmount()};
}
