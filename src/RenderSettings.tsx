import {useEffect, useState} from 'react';
import {GlassButton} from './components/liquid-glass/glass-button';
import {Switch} from './components/liquid-glass/controls/Switch';
import {GlassSelect} from './components/liquid-glass/glass-select';
import {tr} from './i18n';
import {readRenderSettings,renderVariant,settingsKey, type RenderMode, type RenderSettings as Preferences} from './render/preferences.mjs';
import {readReports,saveReports,flush,uploadReports,type Histograms,type Metric,type RenderReport} from './render/diagnostics';
import {bins,edgesFor,histogramSize,mergeMetrics,percentile} from './render/report-shape.mjs';
import './render-settings.css';

const names:Record<RenderMode,string>={auto:'自动选择',previous:'原版渲染',webgpu:'最新版 WebGPU'};
const metrics:Record<Metric,[string,string]> = {
  inkMs:['触笔事件到墨迹交付','ms'],
  frameFps:['浏览器交互帧率','FPS'],
  writingFps:['书写更新帧率','FPS'],
  navigationFps:['画板平移与缩放帧率','FPS'],
  frameMs:['交互帧间隔','ms'],
  cpuMs:['纸面主线程绘制与提交','ms'],
  gpuMs:['纸面 GPU 执行','ms'],
  queueMs:['纸面提交后的队列完成时间','ms'],
  pending:['纸面在途 GPU 提交',''],
  uploadKiB:['单次提交的纸面纹理上传','KiB'],
  textureMiB:['纸面纹理估算占用','MiB'],
  cachePercent:['纸面图块命中率','%']
};
const keys=Object.keys(metrics) as Metric[];
function metricValue(values:number[],key:Metric,q:number) {
  const sample=percentile(values,key,q);
  if(!sample)return '—';
  const exact=key.endsWith('Fps') && values.length===bins[key].length+1;
  return (sample.overflow?'>':exact?'':'≤')+sample.value;
}
function Distribution({report,metric}: {report:RenderReport;metric:Metric}) {
  const [name,unit]=metrics[metric];
  const values=report.metrics[metric] ?? [];
  const total=histogramSize(values);
  const edges=edgesFor(metric,values);
  const stride=edges.length>100?6:1;
  const bars=Array.from({length:Math.ceil(edges.length/stride)},(_,i)=>histogramSize(values.slice(i*stride,Math.min(edges.length,(i+1)*stride))));
  bars.push(values[edges.length]??0);
  const highest=Math.max(1,...bars);
  return <article className="render-chart">
    <h4>{tr(name)}{unit && <small> {unit}</small>}</h4>
    {total ? <>
      <div className="render-histogram" aria-hidden="true">
        {bars.map((count,i)=><i key={i} style={{'--bar':count/highest} as React.CSSProperties}
          title={`${i*stride>=edges.length?'> ': '≤ '}${edges[Math.min((i+1)*stride-1,edges.length-1)]} ${unit} · ${count}`}/>)}
      </div>
      <div className="render-axis" aria-hidden="true"><span>0</span><span>{bins[metric].at(-1)}{unit && ' '+unit}+</span></div>
      <dl className="render-percentiles">
        {(unit==='FPS'?[.05,.5,.95]:[.5,.95,.99]).map(q=><div key={q}><dt>P{q*100}</dt><dd>{metricValue(values,metric,q)}</dd></div>)}
      </dl>
      <p>{tr('{0} 个样本',total)}</p>
    </> : <p>{tr('此模式暂无可用样本')}</p>}
  </article>;
}

const rates=['frameFps','navigationFps','writingFps'] as const;
function frameSummary(current:RenderReport,groups:[string,RenderReport][]){
  // The navigation atlas is hidden during writing. Combine frame counts
  // for this paper profile while keeping the per-backend detail intact.
  if(current.powerSaving===undefined)return current.metrics;
  const summary:Histograms={};
  for(const [,group] of groups){
    if(group.build!==current.build || group.device!==current.device || group.mode!==current.mode ||
       group.variant!==current.variant || group.paper!==current.paper || group.powerSaving!==current.powerSaving)continue;
    for(const key of rates){
      const counts=group.metrics[key];
      if(counts)mergeMetrics(summary,{[key]:counts});
    }
  }
  return summary;
}

export function RenderSettings() {
  const [settings,setSettings]=useState(readRenderSettings);
  const [mode,setMode]=useState(settings.mode);
  const [report,setReport]=useState(readReports);
  const [selected,setSelected]=useState('');
  const [error,setError]=useState(false);
  const [switchKey,resetSwitch]=useState(0);
  const [confirmClear,setConfirmClear]=useState(false);
  useEffect(()=>{
    const refresh=()=>setReport(readReports());
    window.addEventListener('write-report-change',refresh);
    window.addEventListener('storage',refresh);
    flush();
    refresh();
    return ()=>{
      window.removeEventListener('write-report-change',refresh);
      window.removeEventListener('storage',refresh);
    };
  },[]);
  const groups=Object.entries(report.local).reverse();
  const build=document.documentElement.dataset.renderBuild;
  const current=groups.find(([key])=>key===selected) ??
    groups.find(([,group])=>group.build===build && group.mode===settings.mode && group.powerSaving===settings.powerSaving &&
      (group.metrics.frameFps || group.metrics.navigationFps || group.metrics.writingFps)) ??
    groups.find(([,group])=>group.build===build && group.mode===settings.mode && group.powerSaving===settings.powerSaving) ??
    groups.find(([,group])=>group.build===build && group.mode===settings.mode) ??
    groups.find(([,group])=>group.mode===settings.mode) ?? groups.at(0);
  const summary=current && frameSummary(current[1],groups);
  const save=(next:Preferences,reload=false)=>{
    try {localStorage.setItem(settingsKey,JSON.stringify(next));}
    catch {setError(true);resetSwitch(n=>n+1);return;}
    setError(false);
    setSettings(next);
    if (!next.share) saveReports({...readReports(),queue:[]});
    if (reload) location.reload();
    else if (next.share) void uploadReports();
  };
  const actual=document.documentElement.dataset.renderVariant ?? renderVariant(settings.mode);
  const title=(group:RenderReport)=>tr(names[group.mode])+' · '+group.paper+
    (group.powerSaving===undefined?'':' · '+tr(group.powerSaving?'省电模式':'标准画质'));
  const backend=document.querySelector('canvas.paper.ready')?.getAttribute('data-renderer') ?? document.documentElement.dataset.lastPaper;
  return <>
    <section className="settings-section render-settings" aria-labelledby="render-settings-title">
      <h2 id="render-settings-title">{tr('渲染模式')}</h2>
      <div className="settings-row">
        <span>{tr('选择渲染模式')}</span>
        <GlassSelect className="appearance-select" label={<span className="sr">{tr("选择渲染模式")}</span>} value={mode} onValueChange={value=>{if(value)setMode(value as RenderMode);}}
          options={Object.entries(names).map(([value,label])=>({value,label:tr(label)}))}/>
      </div>
      <p>{tr('自动模式优先使用 WebGPU，浏览器不支持时会自动切换。遇到显示问题可选原版。')}</p>
      <p className="render-active">{tr('当前生效')} <strong>{tr(names[settings.mode])} · {tr(actual==='previous'?'原版渲染':'新版渲染')}{backend && ' · '+tr('最近画板')+' '+backend}</strong></p>
      {mode!==settings.mode && <GlassButton size="lg" onClick={()=>{flush();save({...settings,mode},true);}}>{tr('应用并重新加载')}</GlassButton>}
      <div className="render-switch">
        <Switch key={switchKey} label={tr('省电模式')} checked={settings.powerSaving} size="lg" labelSide="left"
          onChange={powerSaving=>{flush();save({...settings,powerSaving},true);}}/>
      </div>
      <p>{tr('开启后重新加载，关闭所有液态玻璃效果，改用普通控件。画板渲染、笔迹和文档清晰度不变。')}</p>
      {error && <p role="alert">{tr('无法保存渲染设置，请检查浏览器的本机存储权限。')}</p>}
    </section>
    <section className="settings-section render-settings" aria-labelledby="render-report-title">
      <div className="settings-row render-report-heading">
        <h2 id="render-report-title">{tr('渲染性能报告')}</h2>
        <GlassButton size="lg" onClick={()=>{flush();save({...settings,recording:!settings.recording},true);}}>
          {tr(settings.recording?'结束采样':'开始采样')}
        </GlassButton>
      </div>
      <p>{tr(settings.recording?'采样已开启。返回画板写几笔、平移或缩放，再打开这里查看。':'开始后返回画板，用 Apple Pencil 落笔、连续书写，再平移和缩放。切换模式后可重复同一组动作。')}</p>
      {summary && <div className="frame-summary">
        {rates.filter(key=>key!=='writingFps' || summary.writingFps).map(key=><div key={key}>
          <span>{tr(metrics[key][0])} · P50</span>
          <strong>{metricValue(summary[key]??[],key,.5)} FPS</strong>
          <small>{tr('{0} 个样本',histogramSize(summary[key]??[]))}</small>
        </div>)}
      </div>}
      {current && <p className="report-source">{title(current[1])} · {current[1].build}{current[1].build!==build && ' · '+tr('历史版本')}</p>}
      <p>{tr('画板显示最近一次采样。书写、平移或缩放至少跨两帧才有读数。网页无法强制屏幕以 120 Hz 刷新。')}</p>
      <div className="render-switch">
        <Switch key={switchKey} label={tr('把性能统计发送给 Miles Write')} checked={settings.share} size="lg" labelSide="left"
          onChange={share=>save({...settings,share})}/>
      </div>
      <p>{tr('上报包含设备类别、渲染版本、后端、省电模式和直方图。画板内容、触笔坐标、压力和账户标识不会写入性能记录。服务端保留 30 天。')}</p>
      <p role="status">{settings.share ? tr('本机待上传 {0} 批 · 已收到 {1} 批',report.queue.length,report.uploaded) : tr('采样只保存在此浏览器')}</p>
      <p className="render-method">{tr('触笔延迟从真实触笔事件的时间戳算到墨迹 Canvas 绘制或 Worker 交付。浏览器帧回调间隔、GPU 时戳和队列完成时间分别统计。屏幕实际出光延迟、整机内存和功耗无法由此报告测量。')}</p>
      {current ? <>
        <div className="render-compare-wrap">
          <table className="render-compare">
            <caption>{tr('本机模式对照')}</caption>
            <thead><tr><th scope="col">{tr('模式 / 纸面后端')}</th><th scope="col">{tr('触笔 P50')}</th><th scope="col">{tr('触笔 P95')}</th><th scope="col">{tr('帧间隔 P95')}</th><th scope="col">{tr('画板帧率 P50')}</th></tr></thead>
            <tbody>{groups.map(([key,group])=><tr key={key}>
              <th scope="row"><button type="button" aria-pressed={key===current[0]} onClick={()=>setSelected(key)}>{title(group)}
                {groups.some(([otherKey,other])=>otherKey!==key && other.mode===group.mode && other.paper===group.paper)
                  && <small className="render-build">{group.build} · {tr('玻璃 {0} · 工具栏 {1} · 控件 {2}',group.glass,group.atlas,group.controls)}</small>}
              </button></th>
              <td>{metricValue(group.metrics.inkMs??[],'inkMs',.5)} <small>ms</small></td>
              <td>{metricValue(group.metrics.inkMs??[],'inkMs',.95)} <small>ms</small></td>
              <td>{metricValue(group.metrics.frameMs??[],'frameMs',.95)} <small>ms</small></td>
              <td>{metricValue(group.metrics.navigationFps??[],'navigationFps',.5)} <small>FPS</small></td>
            </tr>)}</tbody>
          </table>
        </div>
        <h3>{title(current[1])}</h3>
        <p>{tr('玻璃 {0} · 工具栏 {1} · 控件 {2}',current[1].glass,current[1].atlas,current[1].controls)} · <code>{current[1].build}</code></p>
        <p>{tr('新版帧率精确到整数，≤ 表示旧帧率或其他指标的区间上界。GPU 数据按设备能力显示。')}</p>
        <p>{tr('每半秒或手势结束时统计浏览器回调、书写和视野更新。同一帧只计一次。P5 表示较慢时段。')}</p>
        <div className="render-charts">{keys.map(key=><Distribution key={key} metric={key} report={current[1]}/>)}</div>
        {confirmClear ? <div className="settings-row"><p>{tr('删除本机统计和待传批次？')}</p><GlassButton size="lg" onClick={()=>setConfirmClear(false)}>{tr('取消')}</GlassButton>
          <GlassButton size="lg" onClick={()=>{saveReports({local:{},queue:[],uploaded:0});setConfirmClear(false);}}>{tr('确认清除')}</GlassButton></div>
          : <GlassButton size="lg" onClick={()=>setConfirmClear(true)}>{tr('清除本机报告')}</GlassButton>}
      </> : <p>{tr('还没有性能样本')}</p>}
    </section>
  </>;
}
