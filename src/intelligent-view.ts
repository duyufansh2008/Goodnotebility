import {createElement, Component, type ReactNode} from 'react';
import {createRoot} from 'react-dom/client';
import {Renderer,createLibrary} from '@openuidev/react-lang';
import {intelligentComponents,ThemeProvider} from '@openuidev/intelligent-ui-library';

// Local learning controls only. Remote media and model-generated navigation have no role here.
const names=new Set(['Col','Row','Card','Grid','Title','Text','Label','Badge','Divider','Table',
  'Math','Flashcard','Slider','Checkbox','Chart','RadioGroup','SegmentedControl']);
const library=createLibrary({components:intelligentComponents.filter(c=>names.has(c.name))});

class ContentBoundary extends Component<{children:ReactNode},{failed:boolean}> {
  state={failed:false};
  static getDerivedStateFromError(){return {failed:true};}
  render(){return this.state.failed?'互动内容未能显示':this.props.children;}
}

export function mountIntelligentView(host:HTMLElement){
  const root=createRoot(host);
  return {
    render(program:string,streaming:boolean){
      root.render(createElement(ContentBoundary,{children:createElement(ThemeProvider,{mode:'light',
        children:createElement(Renderer,{response:program,library,isStreaming:streaming})})}));
    },
    destroy(){root.unmount();}
  };
}
