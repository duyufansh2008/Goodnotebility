import {language,tr} from './i18n';
import {useState} from 'react';
import {createRoot} from 'react-dom/client';
import {GlassButton} from './components/liquid-glass/glass-button';
import {Switch} from './components/liquid-glass/controls/Switch';
import {policies} from './policies';
import './board-glass.css';

type Props={online:boolean;enabled:boolean;status:string;local:string;legacy:boolean;personal:boolean;google:boolean;title:string;
  rename:(s:string)=>Promise<void>;toggle:(v:boolean)=>Promise<void>;migrate:()=>Promise<void>;logout:()=>void};
function AccountControls(p:Props){
  const [open,show]=useState(false),[action,setAction]=useState(''),[name,setName]=useState(''),[error,setError]=useState(''),[busy,working]=useState(false);
  async function run(fn:()=>Promise<void>){
    working(true);setError('');
    try{await fn();setAction('');}catch(e){setError((e as Error).message || tr('操作未完成，请重试'));}finally{working(false);}
  }
  return <div className="account-area" onKeyDown={e=>{if(e.key==='Escape'){show(false);setAction('');e.stopPropagation();}}}>
    <GlassButton size="sm" aria-expanded={open} onClick={()=>{show(!open);setAction('');setError('');}}>{tr('画板与账户')}</GlassButton>
    {open && <section className="account-sheet" aria-label={tr('画板与账户')}>
      {p.personal && <><h2>{p.title || tr('当前画板')}</h2><p>{p.local}</p>
      {action!=='rename' && <GlassButton size="sm" onClick={()=>{setName(p.title);setAction('rename');}}>{tr('重命名')}</GlassButton>}</>}
      {p.google && <div className="drive-setting">
        <Switch controlled label={tr('Google Drive 自动同步')} checked={p.enabled} onChange={v=>{setError('');if(v)setAction('drive');else void run(()=>p.toggle(false));}}/>
        <p role="status">{p.status}</p>
      </div>}
      {p.enabled && (p.status.includes(tr('请重新授权 Google Drive')) || p.status.includes(tr('Google 授权需要重新连接'))) && <GlassButton size="sm" onClick={()=>setAction('drive')}>{tr('重新授权')}</GlassButton>}
      {action==='drive' && <div><p>{tr('开启后，浏览器会把此账户的画板和附件同步到你的 Google Drive 应用专用目录。Miles Write 无法读取你的普通 Drive 文件。')}</p>
        <GlassButton size="md" disabled={busy || !p.online} onClick={()=>void run(()=>p.toggle(true))}>{tr('同意并授权 Google Drive')}</GlassButton></div>}
      {action==='rename' && <form onSubmit={e=>{e.preventDefault();if(name.trim())void run(()=>p.rename(name.trim()));}}>
        <label>{tr('画板名称')}<input maxLength={100} autoFocus value={name} onChange={e=>setName(e.target.value)}/></label>
        <GlassButton type="submit" size="sm" disabled={busy || !name.trim()}>{tr('保存名称')}</GlassButton></form>}
      {p.legacy && action!=='legacy' && <GlassButton size="sm" onClick={()=>setAction('legacy')}>{tr('取回本机旧画板')}</GlassButton>}
      {action==='legacy' && <div><p>{tr('旧版画板未关联账户。确认这些画板属于你后，会把它们复制到当前 Google 账户。')}{p.enabled?tr('已开启同步，副本也会上传到 Drive。'):tr('副本将先保存在本机。')}</p>
        <GlassButton size="md" disabled={busy} onClick={()=>void run(p.migrate)}>{tr('确认归入当前账户')}</GlassButton></div>}
      {action && <button type="button" disabled={busy} onClick={()=>setAction('')}>{tr('取消')}</button>}
      {error && <p role="alert">{error}</p>}
      <button type="button" className="account-logout" onClick={p.logout}>{tr('退出登录')}</button>
      <nav className="policy-links">{policies.map(policy=><a key={policy.path} href={policy.path}>{policy.copy[language].title}</a>)}</nav>
    </section>}
  </div>;
}
export function accountControls(host:HTMLElement){
  const root=createRoot(host);
  return {render:(p:Props)=>root.render(<AccountControls {...p}/>),destroy:()=>root.unmount()};
}
