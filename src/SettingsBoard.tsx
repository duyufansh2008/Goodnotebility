import { useLayoutEffect, useRef, useState } from 'react';
import { createRoot } from 'react-dom/client';
import { Field, FieldLabel } from '@ui-sdk/react/field';
import { GlassButton } from './components/liquid-glass/glass-button';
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
  title: string;
  name: string;
  rename: (value: string) => Promise<void>;
  toggle: (enabled: boolean) => Promise<void>;
  migrate: () => Promise<void>;
  logout: () => Promise<void>;
  openJournal: () => void;
  back: () => void;
};

type Action = '' | 'rename' | 'drive' | 'legacy';

function SettingsBoard(p: Props) {
  const [action, setAction] = useState<Action>('');
  const [name, setName] = useState('');
  const [error, setError] = useState('');
  const [busy, working] = useState(false);
  const heading = useRef<HTMLHeadingElement>(null);
  useLayoutEffect(() => { heading.current?.focus({preventScroll:true}); }, []);

  async function run(fn: () => Promise<void>) {
    working(true);
    setError('');
    try { await fn(); setAction(''); }
    catch (e) { setError((e as Error).message || tr('操作未完成，请重试')); }
    finally { working(false); }
  }

  return <div className="settings-content">
    <header className="settings-header">
      <h1 ref={heading} tabIndex={-1}>{tr('设置')}</h1>
      <GlassButton disabled={busy} onClick={p.back}>{tr('返回画板')}</GlassButton>
    </header>
    <section className="settings-section" aria-label={tr('更新日志')}>
      <div className="settings-row">
        <h2>{tr('更新日志')}</h2>
        <GlassButton disabled={busy} onClick={p.openJournal}>{tr('查看更新日志')}</GlassButton>
      </div>
    </section>
    <section className="settings-section" aria-labelledby="board-account-title">
      <h2 id="board-account-title">{tr('画板与账户')}</h2>
      <div className="settings-row">
        <div className="settings-board-name"><strong>{p.title}</strong><p>{tr('已存本机')}</p></div>
        {action !== 'rename' && <GlassButton disabled={busy} onClick={() => { setName(p.name); setAction('rename'); }}>{tr('重命名')}</GlassButton>}
      </div>
      {action === 'rename' && <form className="settings-form" onSubmit={e => { e.preventDefault(); if (name.trim()) void run(() => p.rename(name.trim())); }}>
        <Field name="title">
          <FieldLabel>{tr('画板名称')}</FieldLabel>
          <GlassInput value={name} onValueChange={setName} maxLength={100} autoFocus disabled={busy} clearLabel={tr('清除画板名称')} className="w-full"/>
        </Field>
        <div className="settings-actions">
          <GlassButton disabled={busy} onClick={() => setAction('')}>{tr('取消')}</GlassButton>
          <GlassButton type="submit" disabled={busy || !name.trim()}>{tr('保存名称')}</GlassButton>
        </div>
      </form>}
      {p.google && <div className="settings-drive">
        <Switch label={tr('Google Drive 自动同步')} size="md" labelSide="left" checked={p.enabled} disabled={busy}
          onChange={value => { setError(''); if (value) setAction('drive'); else void run(() => p.toggle(false)); }}/>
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
  </div>;
}

export function settingsBoard(host: HTMLElement) {
  const root = createRoot(host);
  return {render: (props: Props) => root.render(<SettingsBoard {...props}/>), destroy: () => root.unmount()};
}
