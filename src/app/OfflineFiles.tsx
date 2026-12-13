import {useState,useEffect} from 'react';
import {Button} from '../components/controls';
import {tr} from '../locales/i18n';
import {offlineFiles,type OfflineState} from './offline';

export function OfflineFiles(){
  const [state,setState]=useState<OfflineState|'checking'|'loading'>('checking');
  useEffect(()=>{
    let alive=true;
    const refresh=()=>void offlineFiles('status').then(s=>{if(alive)setState(current=>current==='loading'?current:s);});
    refresh();
    navigator.serviceWorker?.addEventListener('controllerchange',refresh);
    window.addEventListener('write-offline-ready',refresh);
    return ()=>{alive=false;navigator.serviceWorker?.removeEventListener('controllerchange',refresh);window.removeEventListener('write-offline-ready',refresh);};
  },[]);
  const messages={
    checking:tr('正在检查离线文件'),core:tr('离线书写已就绪，PDF 和公式仍需下载'),
    workspace:tr('离线书写、PDF 阅读和公式已就绪'),loading:tr('正在补齐离线文件…'),
    full:tr('完整离线包已就绪，AI 提问和同步仍需联网'),error:tr('离线文件未就绪，请联网重试并检查存储空间')
  };
  return <div className="settings-drive">
    <p role="status">{messages[state]}</p>
    {state!=='full' && <Button size="lg" disabled={state==='checking' || state==='loading'} onClick={async()=>{
      setState('loading');setState(await offlineFiles('full'));
    }}>{tr('下载完整离线包')}</Button>}
  </div>;
}
