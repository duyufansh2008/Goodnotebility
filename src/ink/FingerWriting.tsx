import {Switch} from '../components/controls';
import {tr} from '../locales/i18n';
import {createRoot} from 'react-dom/client';
import '../components/board-glass.css';

export function fingerWritingSwitch(host:HTMLElement,onChange:(checked:boolean)=>void){
  const root=createRoot(host);
  return {
    render(checked:boolean){root.render(<Switch label={tr("手指书写")} labelSide="left" checked={checked} onChange={onChange}/>);},
    destroy(){root.unmount();}
  };
}
