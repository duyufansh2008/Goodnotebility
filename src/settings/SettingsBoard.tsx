import {OfflineFiles} from '../app/OfflineFiles';
import {Button,Choice,Switch,TextInput,AlertContent} from '../components/controls';
import {RenderSettings} from './RenderSettings';
import { useLayoutEffect, useRef, useState, useSyncExternalStore } from 'react';
import { createRoot } from 'react-dom/client';
import { Field, FieldLabel } from '@ui-sdk/react/field';
import { createConfirm, GlassDialog, GlassDialogClose, GlassDialogDescription,
  GlassDialogFooter, GlassDialogTitle } from '../components/liquid-glass/glass-dialog';
import { language, tr } from '../locales/i18n';
import { policies } from '../app/policies';
import '../components/board-glass.css';
import './settings.css';

import type {LocalSearch,Status} from '../search/types';
type Props = {
  search?:LocalSearch;
  searchStatus:Status;
  fromHome:boolean;
  online: boolean;
  autoNaming:boolean;
  setNaming:(value:boolean)=>void;
  revoking:boolean;
  retryRevoke:()=>Promise<void>|undefined;
  enabled: boolean;
  status: string;
  legacy: boolean;
  google: boolean;
  boards: {id: number; name: string; current: boolean; recovery:boolean}[];
  rename: (id: number, value: string) => Promise<void>;
  keep: (id:number)=>Promise<void>;
  remove: (id: number) => Promise<void>;
  create: () => Promise<void>;
  toggle: (enabled: boolean) => Promise<void>;
  migrate: () => Promise<void>;
  logout: () => Promise<void>;
  openJournal: () => void;
  tutorial: (trigger:HTMLElement) => void;
  ready: () => void;
  back?: () => void;
};

const sections = [
  {id:'paper', label:tr('纸张'), icon:'M12 3a9 9 0 1 0 9 9 9 9 0 0 0-9-9Zm0 0v18M12 7a5 5 0 0 1 0 10'},
  {id:'performance', label:tr('性能'), icon:'M4 18a9.5 9.5 0 1 1 16 0M12 14l4-6M6 12H5m14 0h-1M8 8l-1-1M12 6V5M10 16a2 2 0 1 0 4 0 2 2 0 0 0-4 0'},
  {id:'boards', label:tr('画板'), icon:'M6 3h12a2 2 0 0 1 2 2v14a2 2 0 0 1-2 2H6a2 2 0 0 1-2-2V5a2 2 0 0 1 2-2Zm2 0v18m4-13h4'},
  {id:'search', label:tr('搜索'), icon:'M16 16l5 5M18 10.5a7.5 7.5 0 1 1-15 0 7.5 7.5 0 1 1 15 0Z'},
  {id:'account', label:tr('账户'), icon:'M16 8a4 4 0 1 1-8 0 4 4 0 0 1 8 0ZM4 20a8 6 0 0 1 16 0Z'},
] as const;
type Section=typeof sections[number]['id'];

function PaperPreview(){
  return <div className="settings-paper" aria-hidden="true">
    <div className="paper-grid"/>
    <svg viewBox="0 0 280 116" fill="none" strokeLinecap="round" strokeLinejoin="round">
      <path d="M50 77 Q124 59 220 66" stroke="#ffc941" strokeWidth="21" opacity=".52"/>
      <g stroke="currentColor" strokeWidth="3.6">
        <path d="M47 76 Q69 36 87 28 Q91 29 74 70 Q102 34 116 31 Q122 33 98 73 Q91 90 119 63"/>
        <path d="M129 52 Q110 85 131 72 Q158 56 162 30 C166 9 136 52 140 74 Q144 85 172 61 C184 46 164 46 158 65 C153 83 176 77 190 57 M136 39l-1 2 M204 50 Q179 51 196 65 C216 80 172 83 187 72 Q207 62 221 62"/>
      </g>
      <path d="M77 93 Q151 77 212 85" stroke="#3485dc" strokeWidth="3"/>
    </svg>
  </div>;
}

const appearanceOptions = [
  {value: 'system', label: tr('跟随系统')},
  {value: 'light', label: tr('浅色')},
  {value: 'dark', label: tr('深色')},
];
const patternOptions = [
  {value: 'dots', label: tr('点')},
  {value: 'lines', label: tr('线')},
  {value: 'blank', label: tr('空白')},
];
const colorOptions = [
  {value: 'auto', label: tr('跟随外观')},
  {value: 'white', label: tr('白色')},
  {value: 'black', label: tr('黑色')},
  {value: 'cream', label: tr('奶黄护眼色')},
];
const preferenceNames = ['appearance','paperPattern','paperColor'] as const;
const preferenceSnapshot = () => preferenceNames.map(name => document.documentElement.dataset[name] ?? '').join('/');
function observePreferences(update: () => void) {
  const observer = new MutationObserver(update);
  observer.observe(document.documentElement,{attributeFilter:['data-appearance','data-paper-pattern','data-paper-color']});
  return () => observer.disconnect();
}

function PreferenceSelect({name,label,options,value}: {
  name: typeof preferenceNames[number]; label: string; options: typeof appearanceOptions; value: string;
}) {
  return <div className="settings-row appearance-row">
    <span>{label}</span>
    <Choice className="appearance-select" label={<span className="sr">{label}</span>}
      options={options} value={value || options[0].value}
      onValueChange={next => { if (next) document.documentElement.dataset[name] = next; }}/>
  </div>;
}

type Action = '' | 'drive' | 'legacy';

function SearchSettings({search,searchStatus:s}:Props){
  const [error,setError]=useState('');
  const apply=(enabled:boolean,model=s.model,clear=false)=>{
    try{setError('');search?.settings(enabled,model,clear);}
    catch{setError(tr('无法保存设置'));}
  };
  return <section className="settings-section" aria-labelledby="search-title">
    <h2 id="search-title">{tr('手写识别与全局搜索')}</h2>
    <div className="settings-drive">
      <Switch size="lg" labelSide="left" label={tr('本机搜索')} checked={s.enabled}
        disabled={!search} onChange={value=>apply(value)}/>
      <p>{tr('开启后才下载识别文件。笔迹识别、索引和搜索都在这台设备上完成，索引不随画板同步。')}</p>
      <p>{tr('标准版约 39–52 MB，高精度版约 94–107 MB。建议使用无线局域网。')}</p>
    </div>
    {s.enabled && <>
      <Choice value={s.model} label={tr('识别模型')} options={[{value:'small',label:tr('标准')},{value:'medium',label:tr('高精度')}]}
        onValueChange={v=>{if(v==='small'||v==='medium')apply(true,v);}}/>
      <div className="settings-drive">
        <p role="status">{s.note}{s.backend?' · '+s.backend:''}</p>
        {s.stage!=='failed' && <progress className="model-progress" max={100} value={s.stage==='load'?undefined:s.progress} aria-label={tr('搜索准备进度')}/>}
      </div>
      <div className="settings-actions">
        <Button size="lg" onClick={()=>apply(true,s.model,s.stage!=='failed')}>{tr(s.stage==='failed'?'重试':'重建索引')}</Button>
      </div>
    </>}
    {!s.enabled && s.note && <p role="status">{s.note}</p>}
    {!s.enabled && <Button size="lg" onClick={()=>apply(false,s.model,true)}>{tr('清除本机搜索索引')}</Button>}
    {error && <p role="alert">{error}</p>}
  </section>;
}
function SettingsBoard(p: Props) {
  const [section, setSection]=useState<Section>(()=>sections.find(item=>item.id===location.hash.slice(1))?.id ??
    (p.boards.length ? 'paper' : 'boards'));
  function navigate(id:Section){
    if(id===section)return;
    history.replaceState(history.state,'','#'+id);
    setSection(id);
  }
  const [theme, pattern, paperColor] = useSyncExternalStore(observePreferences, preferenceSnapshot).split('/');
  const [driveSwitchVersion, resetDriveSwitch] = useState(0);
  const [action, setAction] = useState<Action>('');
  const [renaming, setRenaming] = useState<number>();
  const [name, setName] = useState('');
  const [confirmDelete] = useState(() => createConfirm());
  const [deletingCopy,setDeletingCopy]=useState(false);
  const [deleteTitle, setDeleteTitle] = useState('');
  const [error, setError] = useState('');
  const [boardError, setBoardError] = useState('');
  const [busy, working] = useState(false);
  const heading = useRef<HTMLHeadingElement>(null);
  useLayoutEffect(() => { heading.current?.focus({preventScroll:true}); p.ready(); }, []);

  async function run(fn: () => Promise<void>, report = setError) {
    working(true);
    report('');
    try { await fn(); setAction(''); setRenaming(undefined); }
    catch (e) { report((e as Error).message || tr('操作未完成，请重试')); }
    finally { working(false); }
  }

  async function remove(id: number, title: string) {
    setDeleteTitle(title);setDeletingCopy(!!p.boards.find(b=>b.id===id)?.recovery);
    if (await confirmDelete()) {
      await run(() => p.remove(id),setBoardError);
      heading.current?.focus({preventScroll:true});
    }
  }

  return <div className="settings-content">
    <header className="settings-header">
      <h1 ref={heading} tabIndex={-1}>{tr('设置')}</h1>
      {p.back && <Button size="lg" disabled={busy} onClick={p.back} iconPosition="start"
        icon={<svg viewBox="0 0 24 24" aria-hidden="true"><path d="m15 5-7 7 7 7" stroke="currentColor" strokeWidth="2.5" strokeLinecap="round" fill="none"/></svg>}>
        {tr(p.fromHome?'返回主页':'返回画板')}
      </Button>}
    </header>
    <nav className="settings-navigation" aria-label={tr('设置')}>
      {sections.map(({id,label,icon})=>
        <Button key={id} size="lg" material="tinted" disabled={busy} pull={false}
          aria-current={id===section?'page':undefined} onClick={()=>navigate(id)}
          className={id===section?'bg-[#2264b9] text-white':'bg-[#e8eff8] text-[#234363] dark:bg-[#323d4d] dark:text-white'}
          iconPosition="start" icon={<svg viewBox="0 0 24 24" aria-hidden="true" fill="none" stroke="currentColor"
            strokeWidth="1.8" strokeLinejoin="round" strokeLinecap="round"><path d={icon}/></svg>}>
          {label}
        </Button>)}
    </nav>
    <div key={section} className="settings-detail" data-section={section}>
    {section==='paper' && <>
      <section className="settings-section" aria-labelledby="paper-title">
        <h2 id="paper-title">{tr('外观与纸张')}</h2>
        <PaperPreview/>
        <PreferenceSelect name="appearance" label={tr('外观')} options={appearanceOptions} value={theme}/>
        <PreferenceSelect name="paperPattern" label={tr('背景图案')} options={patternOptions} value={pattern}/>
        <PreferenceSelect name="paperColor" label={tr('纸张颜色')} options={colorOptions} value={paperColor}/>
      </section>
      <section className="settings-section"><h2>{tr("离线使用")}</h2><OfflineFiles/></section>
      <section className="settings-section settings-resources" aria-label={tr('入门教程')}>
        <Button size="lg" disabled={busy} onClick={event=>p.tutorial(event.currentTarget)}>{tr('重看教程')}</Button>
        <Button size="lg" disabled={busy} onClick={p.openJournal}>{tr('查看更新日志')}</Button>
      </section>
    </>}
    {section==='search' && <SearchSettings {...p}/>}
    {section==='performance' && <RenderSettings/>}
    {section==='boards' &&
    <section className="settings-section" aria-labelledby="settings-boards-title">
      <div className="settings-row">
        <h2 id="settings-boards-title">{tr('我的画板')}</h2>
        <Button size="lg" disabled={busy} onClick={() => run(p.create,setBoardError)}>{tr('新建画板')}</Button>
      </div>
      {p.boards.length ? <ul className="settings-board-list">
        {p.boards.map(({id, name: saved, current,recovery}) => {
          const title=saved || tr('画板 ')+id;
          return <li key={id} className="settings-board-entry">
            <div className="settings-row">
              <div className="settings-board-name">
                <strong>{title}</strong>
                {recovery && <p>{tr('另一台设备已删除原画板。未同步的内容只保留在本机，直到你选择另存或删除。')}</p>}
                {current && <p>{tr('当前画板')}</p>}
              </div>
              <div className="settings-actions settings-board-actions">
                {recovery && <Button size="lg" disabled={busy} onClick={()=>run(()=>p.keep(id),setBoardError)}>{tr('另存为正常画板')}</Button>}
                <Button size="lg" disabled={busy || renaming === id} aria-label={tr('重命名「{0}」',title)}
                  onClick={() => { setBoardError(''); setRenaming(id); setName(saved); }}>{tr('重命名')}</Button>
                <Button size="lg" disabled={busy} aria-label={tr('删除「{0}」',title)}
                  material="tinted" className="bg-[#fae7ea] text-[#9d2033] dark:bg-[#562c39] dark:text-[#ffccd3]" onClick={() => void remove(id,title)}>{tr('删除')}</Button>
              </div>
            </div>
            {renaming === id && <form className="settings-form" onSubmit={e => { e.preventDefault(); if (name.trim()) void run(() => p.rename(id,name.trim()),setBoardError); }}>
              <Field name="title">
                <FieldLabel>{tr('画板名称')}</FieldLabel>
                <TextInput value={name} onValueChange={setName} maxLength={100} autoFocus disabled={busy} clearLabel={tr('清除画板名称')} className="w-full"/>
              </Field>
              <div className="settings-actions">
                <Button size="lg" disabled={busy} onClick={() => setRenaming(undefined)}>{tr('取消')}</Button>
                <Button size="lg" type="submit" disabled={busy || !name.trim()}>{tr('保存名称')}</Button>
              </div>
            </form>}
          </li>;
        })}
      </ul> : <p>{tr('还没有画板')}</p>}
      {boardError && <p role="alert">{boardError}</p>}
    </section>}
    {section==='account' &&
    <section className="settings-section" aria-labelledby="board-account-title">
      <h2 id="board-account-title">{tr('账户与同步')}</h2>
      {p.google && <div className="settings-drive">
        <Switch key={driveSwitchVersion} label={tr('Google Drive 自动同步')} size="lg" labelSide="left" checked={p.enabled} disabled={busy}
          onChange={value => {
            setError('');
            if (value) {
              // The registry switch previews its next state. Authorization is still pending.
              resetDriveSwitch(version => version + 1);
              setAction('drive');
            } else void run(() => p.toggle(false));
          }}/>
        <p role="status">{p.status}</p>
        {p.revoking &&
          <Button size="lg" disabled={busy} onClick={()=>run(async()=>{await p.retryRevoke();})}>{tr('重试移除授权')}</Button>}
        {action !== 'drive' && (p.status.includes(tr('请重新授权 Google Drive')) || p.status.includes(tr('Google 授权需要重新连接'))) &&
          <Button size="lg" disabled={busy} onClick={() => setAction('drive')}>{tr('重新授权')}</Button>}
        {action === 'drive' && <div className="settings-confirm">
          <p>{tr('开启后，浏览器会把此账户的画板和附件同步到你的 Google Drive 应用专用目录。Goodnotebility 无法读取你的普通 Drive 文件。')}</p>
          <div className="settings-actions">
            <Button size="lg" disabled={busy} onClick={() => setAction('')}>{tr('取消')}</Button>
            <Button size="lg" disabled={busy || !p.online} onClick={() => run(() => p.toggle(true))}>{tr('同意并授权 Google Drive')}</Button>
          </div>
        </div>}
      </div>}
      <div className="settings-drive">
        <Switch key={String(p.autoNaming)} label={tr('AI 自动命名')} checked={p.autoNaming} disabled={busy} size="lg" labelSide="left"
          onChange={value=>{try{p.setNaming(value);}catch{setError(tr('无法保存设置'));}}}/>
        <p>{tr('默认使用本机文字或文件名。开启后会将少量文字、文件名和必要的预览发给 AI 服务商，最多取附件前两页。此项与 Drive 同步、主动提问分别控制。')}</p>
      </div>
      {p.legacy && (action === 'legacy' ? <div className="settings-confirm">
        <p>{tr('旧版画板未关联账户。确认这些画板属于你后，会把它们复制到当前 Google 账户。')}{p.enabled ? tr('已开启同步，副本也会上传到 Drive。') : tr('副本将先保存在本机。')}</p>
        <div className="settings-actions">
          <Button size="lg" disabled={busy} onClick={() => setAction('')}>{tr('取消')}</Button>
          <Button size="lg" disabled={busy} onClick={() => run(p.migrate)}>{tr('确认归入当前账户')}</Button>
        </div>
      </div> : <Button size="lg" disabled={busy} onClick={() => setAction('legacy')}>{tr('取回本机旧画板')}</Button>)}
      {error && <p role="alert">{error}</p>}
      <Button size="lg" disabled={busy} onClick={() => run(p.logout)}>{tr('退出登录')}</Button>
      <nav className="policy-links">{policies.map(policy => <a key={policy.path} href={policy.path}>{policy.copy[language].title}</a>)}</nav>
    </section>}
    </div>
    <GlassDialog alert controller={confirmDelete.controller}>
      <AlertContent className="settings-delete-dialog" tint={0.94} blur={20} optics={{frostMix:1}}>
        <GlassDialogTitle>{tr('删除「{0}」？',deleteTitle)}</GlassDialogTitle>
        <GlassDialogDescription>{deletingCopy?tr('删除后将无法恢复这份本机副本。'):p.enabled
          ? tr('画板的笔迹和附件将被删除，并同步到使用此账户的其他设备。此操作无法撤销。')
          : tr('画板的笔迹和附件将从本机删除。以后开启同步时，删除也会同步到其他设备。')}</GlassDialogDescription>
        <GlassDialogFooter>
          <GlassDialogClose>{tr('取消')}</GlassDialogClose>
          <GlassDialogClose variant="solid" value="confirm">{tr('删除画板')}</GlassDialogClose>
        </GlassDialogFooter>
      </AlertContent>
    </GlassDialog>
  </div>;
}

export function settingsBoard(host: HTMLElement) {
  const root = createRoot(host);
  return {render: (props: Props) => root.render(<SettingsBoard {...props}/>), destroy: () => root.unmount()};
}
