import {Choice,AlertContent} from '../components/controls';
import {tr} from '../locales/i18n';
import { createRoot } from 'react-dom/client';
import { type GlassSelectOption } from '../components/liquid-glass/glass-select';
import { createAlertDialogController, GlassDialog, GlassDialogClose,
  GlassDialogDescription, GlassDialogFooter, GlassDialogTitle } from '../components/liquid-glass/glass-dialog';
import '../components/board-glass.css';

type Props = {
  titles:Record<number,string>; board:number; boards:number[]; disabled:boolean; choose:(board:number|'new'|'settings')=>void;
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
    const options:GlassSelectOption[]=boards.map(id=>({value:String(id),label:id===0?tr("设置"):titles[id] || tr("画板 ")+id}));
    options.push({value:'new',label:<span data-new-board>{tr("+新画板")}</span>});
    root.render(<>
      <Choice label={<span className="sr">{tr("切换画板")}</span>} options={options}
        className="board-select" value={String(board)} disabled={disabled} onValueChange={v=>{if(v)choose(v==='new'?'new':v==='0'?'settings':Number(v))}} />
      <GlassDialog alert controller={destination} onOpenChangeComplete={open=>{if(!open)closed();}}>
        <AlertContent>
          <GlassDialogTitle>{tr("将资料添加到哪里？")}</GlassDialogTitle>
          <GlassDialogDescription>{tr("在当前画板可以先拖动调整位置。")}</GlassDialogDescription>
          <GlassDialogFooter>
            <GlassDialogClose>{tr("取消")}</GlassDialogClose>
            <GlassDialogClose value="new">{tr("新建画板")}</GlassDialogClose>
            <GlassDialogClose value="current" variant="solid">{tr("添加到当前画板")}</GlassDialogClose>
          </GlassDialogFooter>
        </AlertContent>
      </GlassDialog>
    </>);
  }
  return {render,ask,destroy(){closed();root.unmount();}};
}
