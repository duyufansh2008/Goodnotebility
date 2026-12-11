import { createRoot } from 'react-dom/client';
import { GlassSelect, type GlassSelectOption } from './components/liquid-glass/glass-select';
import { createAlertDialogController, GlassDialog, GlassDialogClose, GlassDialogContent,
  GlassDialogDescription, GlassDialogFooter, GlassDialogTitle } from './components/liquid-glass/glass-dialog';
import './board-glass.css';

type Props = {
  titles:Record<number,string>; board:number; boards:number[]; disabled:boolean; choose:(board:number|'new')=>void;
};
export function boardControls(host:HTMLElement) {
  const root=createRoot(host);
  const destination=createAlertDialogController();
  let finishClose:(()=>void)|undefined;
  function closed(){finishClose?.();finishClose=undefined;}
  async function ask(){
    // Release the outgoing modal's input capture before mounting the placement dialog.
    const hidden=new Promise<void>(resolve=>{finishClose=resolve;});
    const result=await destination.open();
    if(result.returnValue==='current')await hidden;
    return result;
  }
  function render({titles,board,boards,disabled,choose}:Props){
    const options:GlassSelectOption[]=boards.map(id=>({value:String(id),label:id===0?'更新日志':titles[id] || '画板 '+id}));
    options.push({value:'new',label:<span data-new-board>+新画板</span>});
    root.render(<>
      <GlassSelect label={<span className="sr">切换画板</span>} options={options}
        className="board-select" tempo="quick" value={String(board)} disabled={disabled} onValueChange={v=>{if(v)choose(v==='new'?'new':Number(v))}} />
      <GlassDialog alert controller={destination} onOpenChangeComplete={open=>{if(!open)closed();}}>
        <GlassDialogContent>
          <GlassDialogTitle>将资料添加到哪里？</GlassDialogTitle>
          <GlassDialogDescription>在当前画板可以先拖动调整位置。</GlassDialogDescription>
          <GlassDialogFooter>
            <GlassDialogClose>取消</GlassDialogClose>
            <GlassDialogClose value="new">新建画板</GlassDialogClose>
            <GlassDialogClose value="current" variant="solid">添加到当前画板</GlassDialogClose>
          </GlassDialogFooter>
        </GlassDialogContent>
      </GlassDialog>
    </>);
  }
  return {render,ask,destroy(){closed();root.unmount();}};
}
