import {powerSaving} from './power';
import {Button} from '../components/controls';
import {tr} from '../locales/i18n';
import {useState} from 'react';
import {createRoot} from 'react-dom/client';
import {prepareTransitions,sweepFrom,sweepPage} from '../components/liquid-glass/glass-sweep';
import {googleLogin} from './access';
import {homeCopy,loginLabel} from './home';
import '../components/board-glass.css';

function Login({initial,tryDemo}:{initial:string;tryDemo:()=>void}){
  const [error,setError]=useState(initial),[pending,setPending]=useState(false);
  async function signIn(){
    setPending(true);setError('');
    try{await googleLogin('login');}catch{setError(tr('无法连接 Google，请联网后重试'));setPending(false);}
  }
  return <>
    <div className="home-actions">
      <Button size="lg" material="tinted" className="bg-[#a7f2d7] text-[#132c36]" disabled={pending} onClick={signIn}>
        {pending?tr('正在前往 Google…'):loginLabel}
      </Button>
      <Button size="lg" material="tinted" className="bg-[#243753] text-white" asChild>
        <a href="#try-write" onPointerEnter={()=>{if(!powerSaving)void prepareTransitions();}} onFocus={()=>{if(!powerSaving)void prepareTransitions();}} onClick={event=>{
          if(event.altKey || event.ctrlKey || event.metaKey || event.shiftKey)return;
          event.preventDefault();
          if(powerSaving || !sweepPage({...sweepFrom(event.currentTarget,'center'),colors:['#1c2852','#285bae','#76c5ea','#b5f1d8'],work:Promise.resolve(),change:tryDemo}))tryDemo();
        }}>{homeCopy.try}</a>
      </Button>
    </div>
    {error && <p className="home-login-error" role="alert">{error}</p>}
  </>;
}
export function mountLogin(host:HTMLElement,initial:string,tryDemo:()=>void){
  const root=createRoot(host);root.render(<Login initial={initial} tryDemo={tryDemo}/>);return {destroy:()=>root.unmount()};
}
