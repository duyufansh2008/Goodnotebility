import { useEffect, useLayoutEffect, useRef, useState } from 'react';
import { createRoot } from 'react-dom/client';
import { GlassButton } from './components/liquid-glass/glass-button';
import { tr } from './i18n';
import './board-glass.css';
import './tutorial.css';

const lessons = [
  { id: 'ink', title: '写下第一笔', description: '在右侧选铅笔或荧光笔，用笔或鼠标书写。长按工具可调颜色和粗细，左下角可以撤销或重做。' },
  { id: 'move', title: '在画板上移动', description: '单指平移，双指缩放。想用手指直接写，打开铅笔设置里的手指书写开关。' },
  { id: 'files', title: '在资料上批注', description: '从右侧「文档」导入 PDF、图片、Word 或 PowerPoint。选好放置位置，就能直接在资料上圈画。' },
  { id: 'ask', title: '边写边问', description: '点右侧放大镜，用画布上的公式或图向助教提问。需要时，把解答添加到画板。' },
  { id: 'boards', title: '整理你的画板', description: '左上角切换或新建画板。右侧齿轮打开设置，可重命名、删除、管理 Google Drive 同步或重看教程。' },
] as const;

type Lesson = typeof lessons[number]['id'];

const strokes = [
  { points: [[70, 148], [77, 115], [86, 86], [97, 108], [112, 145], [128, 158], [148, 131], [159, 77], [172, 134], [186, 151], [207, 124], [217, 103], [229, 139], [248, 145], [268, 124], [284, 103], [296, 119], [308, 126], [335, 106]], color: '#2b55b5', width: 4, start: 260, duration: 1040 },
  { points: [[135, 178], [170, 171], [217, 167], [267, 166], [312, 169]], color: '#68dfb5', width: 15, start: 1380, duration: 520 },
];

function smooth(points: number[][]) {
  return points.slice(0, -1).flatMap((current, index) => {
    const next = points[index + 1], before = points[index - 1] ?? current, after = points[index + 2] ?? next;
    return Array.from({length: 12}, (_, sample) => {
      const t = sample / 12;
      return current.map((value, axis) => {
        const b = next[axis], a = before[axis], c = after[axis];
        return value + .5 * ((b-a)*t + (2*a-5*value+4*b-c)*t*t + (3*value-a-3*b+c)*t*t*t);
      });
    });
  }).concat([points[points.length - 1]]);
}

const ink = strokes.map(stroke => ({...stroke, points: smooth(stroke.points)}));

function InkScene() {
  const stage = useRef<HTMLCanvasElement>(null);
  useLayoutEffect(() => {
    const canvas = stage.current;
    const context = canvas?.getContext('2d');
    if (!canvas || !context) return;
    const motion = matchMedia('(prefers-reduced-motion: reduce)');
    const start = performance.now();
    let frame = 0;
    function paint(now: number) {
      if (!context || !canvas) return;
      const time = motion.matches ? 2100 : now - start;
      const scale = canvas.width / 400;
      context.setTransform(scale, 0, 0, scale, 0, 0);
      context.clearRect(0, 0, 400, 240);
      context.lineCap = 'round';
      context.lineJoin = 'round';
      for (const stroke of ink) {
        const progress = Math.max(0, Math.min(1, (time - stroke.start) / stroke.duration));
        const end = Math.floor(progress * (stroke.points.length - 1));
        if (!end) continue;
        context.beginPath();
        for (const [x, y] of stroke.points.slice(0, end + 1)) context.lineTo(x,y);
        context.strokeStyle = stroke.color;
        context.lineWidth = stroke.width;
        context.stroke();
        if (progress < 1) {
          const [x, y] = stroke.points[end];
          context.beginPath();
          context.arc(x, y, 11, 0, 2 * Math.PI);
          context.strokeStyle = '#4b7ee755';
          context.lineWidth = 1.5;
          context.stroke();
        }
      }
      if (time < 2000) frame = requestAnimationFrame(paint);
    }
    paint(start);
    return () => cancelAnimationFrame(frame);
  }, []);
  return <canvas ref={stage} className="tutorial-ink" width={800} height={480}/>;
}

function Scene({lesson}: {lesson:Lesson}) {
  return <div className="tutorial-stage" data-lesson={lesson} aria-hidden="true">
    <div className="tutorial-paper">
      <div className="tutorial-corner"/>
      {lesson === 'ink' && <>
        <InkScene/>
        <div className="tutorial-toolstrip"><img src="/write/nib.svg" alt=""/><i/><i/></div>
      </>}
      {lesson === 'move' && <>
        <div className="tutorial-map"><i/><i/><i/><i/></div>
        <div className="tutorial-touch tutorial-touch-a"/><div className="tutorial-touch tutorial-touch-b"/>
      </>}
      {lesson === 'files' && <div className="tutorial-document">
        <strong>PDF</strong><span/><span/><span/><span/>
        <i className="tutorial-highlight"/>
        <i className="tutorial-file-seal">✓</i>
      </div>}
      {lesson === 'ask' && <>
        <div className="tutorial-equation">a² + b² = c²</div>
        <div className="tutorial-answer">
          <span>{tr('画布助教')}</span><i/><i/><i/>
        </div>
      </>}
      {lesson === 'boards' && <div className="tutorial-stack">
        <div className="tutorial-board-preview" /><div className="tutorial-board-preview" />
        <div className="tutorial-board-preview"><strong>{tr('我的画板')}</strong><i/><i/><b>✓</b></div>
      </div>}
    </div>
  </div>;
}

function Tutorial({close}: {close:() => void}) {
  const [index, setIndex] = useState(0);
  const [replay, setReplay] = useState(0);
  const title = useRef<HTMLHeadingElement>(null);
  const lesson = lessons[index];
  const last = index === lessons.length - 1;
  useLayoutEffect(() => { title.current?.focus({preventScroll:true}); }, []);
  useEffect(() => {
    const escape = (event: KeyboardEvent) => { if (event.key === 'Escape') close(); };
    window.addEventListener('keydown',escape);
    return () => window.removeEventListener('keydown',escape);
  }, [close]);

  return <div className="tutorial-layout">
    <header className="tutorial-header">
      <h1 ref={title} tabIndex={-1}>{tr('入门教程')}</h1>
      <GlassButton onClick={close}>{tr('跳过教程')}</GlassButton>
    </header>
    <div className="tutorial-body">
      <div className="tutorial-copy" aria-live="polite">
        <span className="tutorial-step" aria-label={tr('第 {0} 步，共 {1} 步',index+1,lessons.length)}>{index+1} / {lessons.length}</span>
        <div key={lesson.id} className="tutorial-copy-in">
          <h2>{tr(lesson.title)}</h2>
          <p>{tr(lesson.description)}</p>
        </div>
      </div>
      <Scene key={lesson.id + replay} lesson={lesson.id}/>
    </div>
    <footer className="tutorial-footer">
      <div className="tutorial-nav">
        <GlassButton disabled={index === 0} onClick={() => setIndex(index - 1)}>{tr('上一步')}</GlassButton>
        <GlassButton onClick={() => setReplay(replay + 1)}>{tr('重播动画')}</GlassButton>
      </div>
      <GlassButton material="tinted" className="bg-[#2455ac] text-white" onClick={() => last ? close() : setIndex(index + 1)}>
        {last ? tr('完成教程') : tr('下一步')}
      </GlassButton>
    </footer>
  </div>;
}

export function mountTutorial(host: HTMLElement, close: () => void) {
  const root = createRoot(host);
  root.render(<Tutorial close={close}/>);
  return () => root.unmount();
}
