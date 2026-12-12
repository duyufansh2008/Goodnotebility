import {RenderSettings} from './RenderSettings';
import { useLayoutEffect, useRef, useState, useSyncExternalStore } from 'react';
import { createRoot } from 'react-dom/client';
import { Field, FieldLabel } from '@ui-sdk/react/field';
import { GlassButton } from './components/liquid-glass/glass-button';
import { createConfirm, GlassDialog, GlassDialogClose, GlassDialogContent, GlassDialogDescription,
  GlassDialogFooter, GlassDialogTitle } from './components/liquid-glass/glass-dialog';
import { GlassSelect } from './components/liquid-glass/glass-select';
import { GlassInput } from './components/liquid-glass/glass-input';
import { Switch } from './components/liquid-glass/controls/Switch';
import { language, tr } from './i18n';
import { policies } from './policies';
import './board-glass.css';

type Props = {
  online: boolean;
  enabled: boolean;
  status: string;
  legacy: boolean;
  google: boolean;
  boards: {id: number; name: string; current: boolean}[];
  rename: (id: number, value: string) => Promise<void>;
  remove: (id: number) => Promise<void>;
  create: () => Promise<void>;
  toggle: (enabled: boolean) => Promise<void>;
  migrate: () => Promise<void>;
  logout: () => Promise<void>;
  openJournal: () => void;
  tutorial: () => void;
  ready: () => void;
  back?: () => void;
};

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
    <GlassSelect className="appearance-select" label={<span className="sr">{label}</span>}
      options={options} value={value || options[0].value}
      onValueChange={next => { if (next) document.documentElement.dataset[name] = next; }}/>
  </div>;
}

type Action = '' | 'drive' | 'legacy';

function SettingsBoard(p: Props) {
  const [theme, pattern, paperColor] = useSyncExternalStore(observePreferences, preferenceSnapshot).split('/');
  const [driveSwitchVersion, resetDriveSwitch] = useState(0);
  const [action, setAction] = useState<Action>('');
  const [renaming, setRenaming] = useState<number>();
  const [name, setName] = useState('');
  const [confirmDelete] = useState(() => createConfirm());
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
    setDeleteTitle(title);
    if (await confirmDelete()) {
      await run(() => p.remove(id),setBoardError);
      heading.current?.focus({preventScroll:true});
    }
  }

  return <div className="settings-content">
    <header className="settings-header">
      <h1 ref={heading} tabIndex={-1}>{tr('设置')}</h1>
      {p.back && <GlassButton disabled={busy} onClick={p.back}>{tr('返回画板')}</GlassButton>}
    </header>
    <section className="settings-section" aria-label={tr('外观')}>
      <PreferenceSelect name="appearance" label={tr('外观')} options={appearanceOptions} value={theme}/>
      <PreferenceSelect name="paperPattern" label={tr('背景图案')} options={patternOptions} value={pattern}/>
      <PreferenceSelect name="paperColor" label={tr('纸张颜色')} options={colorOptions} value={paperColor}/>
    </section>
    <RenderSettings/>
    <section className="settings-section" aria-label={tr('更新日志')}>
      <div className="settings-row">
        <h2>{tr('更新日志')}</h2>
        <GlassButton disabled={busy} onClick={p.openJournal}>{tr('查看更新日志')}</GlassButton>
      </div>
    </section>
    <section className="settings-section" aria-label={tr('入门教程')}>
      <div className="settings-row">
        <h2>{tr('入门教程')}</h2>
        <GlassButton disabled={busy} onClick={p.tutorial}>{tr('重看教程')}</GlassButton>
      </div>
    </section>
    <section className="settings-section" aria-labelledby="settings-boards-title">
      <div className="settings-row">
        <h2 id="settings-boards-title">{tr('我的画板')}</h2>
        <GlassButton disabled={busy} onClick={() => run(p.create,setBoardError)}>{tr('新建画板')}</GlassButton>
      </div>
      {p.boards.length ? <ul className="settings-board-list">
        {p.boards.map(({id, name: saved, current}) => {
          const title=saved || tr('画板 ')+id;
          return <li key={id} className="settings-board-entry">
            <div className="settings-row">
              <div className="settings-board-name">
                <strong>{title}</strong>
                {current && <p>{tr('当前画板')}</p>}
              </div>
              <div className="settings-actions settings-board-actions">
                <GlassButton disabled={busy || renaming === id} aria-label={tr('重命名「{0}」',title)}
                  onClick={() => { setBoardError(''); setRenaming(id); setName(saved); }}>{tr('重命名')}</GlassButton>
                <GlassButton disabled={busy} aria-label={tr('删除「{0}」',title)}
                  onClick={() => void remove(id,title)}>{tr('删除')}</GlassButton>
              </div>
            </div>
            {renaming === id && <form className="settings-form" onSubmit={e => { e.preventDefault(); if (name.trim()) void run(() => p.rename(id,name.trim()),setBoardError); }}>
              <Field name="title">
                <FieldLabel>{tr('画板名称')}</FieldLabel>
                <GlassInput value={name} onValueChange={setName} maxLength={100} autoFocus disabled={busy} clearLabel={tr('清除画板名称')} className="w-full"/>
              </Field>
              <div className="settings-actions">
                <GlassButton disabled={busy} onClick={() => setRenaming(undefined)}>{tr('取消')}</GlassButton>
                <GlassButton type="submit" disabled={busy || !name.trim()}>{tr('保存名称')}</GlassButton>
              </div>
            </form>}
          </li>;
        })}
      </ul> : <p>{tr('还没有画板')}</p>}
      {boardError && <p role="alert">{boardError}</p>}
    </section>
    <section className="settings-section" aria-labelledby="board-account-title">
      <h2 id="board-account-title">{tr('账户')}</h2>
      {p.google && <div className="settings-drive">
        <Switch key={driveSwitchVersion} label={tr('Google Drive 自动同步')} size="md" labelSide="left" checked={p.enabled} disabled={busy}
          onChange={value => {
            setError('');
            if (value) {
              // The registry switch previews its next state. Authorization is still pending.
              resetDriveSwitch(version => version + 1);
              setAction('drive');
            } else void run(() => p.toggle(false));
          }}/>
        <p role="status">{p.status}</p>
        {action !== 'drive' && (p.status.includes(tr('请重新授权 Google Drive')) || p.status.includes(tr('Google 授权需要重新连接'))) &&
          <GlassButton disabled={busy} onClick={() => setAction('drive')}>{tr('重新授权')}</GlassButton>}
        {action === 'drive' && <div className="settings-confirm">
          <p>{tr('开启后，浏览器会把此账户的画板和附件同步到你的 Google Drive 应用专用目录。Miles Write 无法读取你的普通 Drive 文件。')}</p>
          <div className="settings-actions">
            <GlassButton disabled={busy} onClick={() => setAction('')}>{tr('取消')}</GlassButton>
            <GlassButton disabled={busy || !p.online} onClick={() => run(() => p.toggle(true))}>{tr('同意并授权 Google Drive')}</GlassButton>
          </div>
        </div>}
      </div>}
      {p.legacy && (action === 'legacy' ? <div className="settings-confirm">
        <p>{tr('旧版画板未关联账户。确认这些画板属于你后，会把它们复制到当前 Google 账户。')}{p.enabled ? tr('已开启同步，副本也会上传到 Drive。') : tr('副本将先保存在本机。')}</p>
        <div className="settings-actions">
          <GlassButton disabled={busy} onClick={() => setAction('')}>{tr('取消')}</GlassButton>
          <GlassButton disabled={busy} onClick={() => run(p.migrate)}>{tr('确认归入当前账户')}</GlassButton>
        </div>
      </div> : <GlassButton disabled={busy} onClick={() => setAction('legacy')}>{tr('取回本机旧画板')}</GlassButton>)}
      {error && <p role="alert">{error}</p>}
      <GlassButton disabled={busy} onClick={() => run(p.logout)}>{tr('退出登录')}</GlassButton>
      <nav className="policy-links">{policies.map(policy => <a key={policy.path} href={policy.path}>{policy.copy[language].title}</a>)}</nav>
    </section>
    <GlassDialog alert controller={confirmDelete.controller}>
      <GlassDialogContent className="settings-delete-dialog" tint={0.94} blur={20} optics={{frostMix:1}}>
        <GlassDialogTitle>{tr('删除「{0}」？',deleteTitle)}</GlassDialogTitle>
        <GlassDialogDescription>{p.enabled
          ? tr('画板的笔迹和附件将被删除，并同步到使用此账户的其他设备。此操作无法撤销。')
          : tr('画板的笔迹和附件将从本机删除。以后开启同步时，删除也会同步到其他设备。')}</GlassDialogDescription>
        <GlassDialogFooter>
          <GlassDialogClose>{tr('取消')}</GlassDialogClose>
          <GlassDialogClose variant="solid" value="confirm">{tr('删除画板')}</GlassDialogClose>
        </GlassDialogFooter>
      </GlassDialogContent>
    </GlassDialog>
  </div>;
}

export function settingsBoard(host: HTMLElement) {
  const root = createRoot(host);
  return {render: (props: Props) => root.render(<SettingsBoard {...props}/>), destroy: () => root.unmount()};
}
