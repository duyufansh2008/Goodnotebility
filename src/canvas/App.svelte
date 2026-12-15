<script lang="ts">
  import {appName} from '../../shared/routes';
  import {displayedText} from '../locales/journal-language';
  import {language,tr} from '../locales/i18n';
  import { flushSync, onMount } from 'svelte';
  import { Drawing } from './canvas';
  import {recording,watchRates} from '../render/diagnostics';
  import { newId, nib, oldGraphite, pencilColor, union, validateBackup } from '../ink/ink';
  import { boardFile, readBoardFile, attachmentSize, checkAttachments, readView, ranges, type BoardView } from '../storage/board-file';
  import type { Camera, Item, Tool } from '../ink/ink';
  import { openNotebook, readNotebook, saveChange, titleDocument } from '../storage/storage';
  import { editorHeight, fontFamily, layoutText, revealNotes, validColor, type TextItem } from '../text/text';
  import { prepareMath } from '../text/canvas-math';
  import { mathSpans } from '../text/math-syntax';
  import { newestRelease, releasePrefix } from '../../shared/releases';
  import {policies,policyNotice,type Policy} from '../app/policies';
  import {privacy,privacyPath} from '../app/privacy-copy';
  import { deferGlassDuringIntro, glass } from '../components/glass';
  import DocumentPlacement from '../documents/DocumentPlacement.svelte';
  import type { boardControls } from './BoardControls';
  import {placeChat,readChat,saveChat,chatBounds,cameraForChat,type BoardChat} from '../assistant/board-chat';
  import {rotatedBounds} from './rotation';
  import type {Hit,LocalSearch} from '../search/types';
  import type {Box} from '../ink/ink';
  import {pdfAnchor,annotationBounds} from '../documents/pdf-ink';
  import BookReader from '../documents/BookReader.svelte';
  import {spreadFrame} from '../documents/book-spread';
  import MediaLayer from '../documents/MediaLayer.svelte';
  import DocumentLayer from '../documents/DocumentLayer.svelte';
  import { SharedJournal } from '../sync/journal';
  import {scoped,type Role} from '../app/access';
  import GlassSlider from '../components/GlassSlider.svelte';
  import FilePanel from '../documents/FilePanel.svelte';
  import { canReadClipboardPdf,clipboardLink,readClipboardPdf,transferFile } from '../documents/file-clipboard';
  import { documentAccept, download, validDocument, isMedia, canTransformFile, type FileItem, pageHit, pageFrames, visibleFrames, type PdfMode, type DocumentItem } from '../documents/documents';
  import Icon from '../components/Icon.svelte';
  import TextFormats from '../text/TextFormats.svelte';
  import type {BoardView as AssistantView,PendingEdit,Target} from '../assistant/assistant-board';
  import type {Source} from '../assistant/assistant-history';
  import AssistantCue from '../assistant/AssistantCue.svelte';
  const loadAssistant=()=>import('../assistant/AssistantPanel.svelte');
  import { snapshot } from '../assistant/ai-snapshot';
  import type { Anchor, InkCue } from '../ink/ai-gesture';
  import type { Stroke } from '../ink/ink';
  import VoicePanel from '../voice/VoicePanel.svelte';
  import BlockSelection from './BlockSelection.svelte';
  import Lasso from './Lasso.svelte';
  import {isStroke,lassoBounds,sameStroke,selectInk,prepareMove,previewInk,transformInk,type InkTransform,type Position} from '../ink/lasso';
  import {mediaTransform,blockBox,contains,containsBlock,editableBlock,sameBlock,type Block} from './blocks';
  import {isSheet} from '../text/sheet';
  import './write.css';

  import {importDocument} from '../documents/local-media';
  import {BoardHistory} from './history';
  import {currentDocument,summarizeBoard} from '../assistant/naming';
  import {genericName} from '../assistant/assistant-media';
  type WorkspaceProps={hit?:Hit;search?:LocalSearch;changed:(id:number,batch:[string,Item|null][])=>void;autoNaming:boolean;cloudStatus:string;enabled:boolean;google:boolean;titles:Record<number,string>;renameBoard:(id:number,title:string,manual?:boolean)=>Promise<void>;role:Role;board:number;boards:number[];initialDoc:string;
    selectBoard:(id:number|'settings'|'home')=>void;createBoard:(doc?:DocumentItem)=>Promise<void>};
  type Demo={title:string;items:(width:number,height:number)=>Item[]};
  type PublicProps=({policy:Policy;demo?:never} | {demo:Demo;policy?:never}) & Partial<Record<keyof WorkspaceProps,never>>;
  let {policy,demo,search,hit,changed,autoNaming=false,cloudStatus='',enabled=false,google=false,titles={},renameBoard,role='offline',board=-1,boards=[],initialDoc='',selectBoard,createBoard}:
    (WorkspaceProps & {policy?:never;demo?:never}) | PublicProps=$props();
  const policyCopy=$derived(policy?.copy[language]);
  const temporary=$derived(!!(policy || demo));
  let policyHeader=$state<HTMLElement>(null!);
  let controls=$state.raw<ReturnType<typeof boardControls>>();
  let loadingControls:Promise<ReturnType<typeof boardControls>|undefined>;
  function mountBoards(host:HTMLElement){
    let mounted=true;
    loadingControls=import('./BoardControls').then(({boardControls})=>{
      if(mounted){controls=boardControls(host);return controls;}
    });
    void loadingControls.catch(()=>message(tr("画板选择器未能载入，请重新打开画布")));
    return {destroy:()=>{mounted=false;controls?.destroy();}};
  }
  let placement=$state.raw<{doc:DocumentItem;previousView:Camera;previousPdf:string;newBoard?:boolean}|null>(null);
  let switching=$state(false),arriving=$state(''),arrivalTimer:ReturnType<typeof setTimeout>;
  $effect(()=>controls?.render({titles:{...titles},board,boards:[...boards,0],disabled:(!loaded && !log) || !!busy || !!placement || switching,choose:id=>void switchTo(id)}));
  // The workspace keys this editor by board; each instance owns one notebook.
  const log=$derived(board===0);
  const personalPaper=$derived(!temporary && !log);
  let boardReveal=$state<'loading'|'entering'|'shown'>('loading');
  function finishReveal(){
    if(personalPaper && loaded && boardReveal!=='shown')boardReveal='shown';
  }
  const readonly=$derived(log && role!=='admin');
  let journal:SharedJournal|undefined;
  let resumeGlass=()=>{};
  type Mode=Tool|'text';
  const tools: {id:Mode; name:string}[]=[{id:'pencil',name:tr("铅笔")},{id:'eraser',name:tr("橡皮")},{id:'marker',name:tr("荧光笔")},{id:'text',name:tr("文字")}];
  const uprightTip={p:0.5,alt:Math.PI/2,az:0,roll:0};
  let tool=$state<Mode>('pencil'), sizes=$state({pencil:3,eraser:26,marker:15,text:20}), angle=$state(35);
  const palette=$derived([tool==='pencil'?[tr("黑"),pencilColor()]:[tr("石墨"),oldGraphite],[tr("蓝"),'#265ebb'],[tr("红"),'#c84549'],[tr("绿"),'#39805b'],[tr("黄"),'#f1d53c'],[tr("紫"),'#885abc']]);
  let colors=$state({pencil:pencilColor(),marker:'#f1d53c',text:'#282828'}), panel=$state(false);
  const fingerWritingKey='miles-write-finger-writing';
  let fingerWriting=$state(false);
  function setFingerWriting(checked:boolean){
    engine.fingerWriting=fingerWriting=checked;
    if(!temporary)try{localStorage.setItem(fingerWritingKey,String(checked));}catch{}
  }
  function mountFingerWriting(host:HTMLElement,value:boolean){
    let mounted=true,control:ReturnType<typeof import('../ink/FingerWriting').fingerWritingSwitch>|undefined;
    void import('../ink/FingerWriting').then(({fingerWritingSwitch})=>{
      if(mounted){control=fingerWritingSwitch(host,setFingerWriting);control.render(value);}
    }).catch(()=>{if(mounted)message(tr("手指书写开关未能载入，请重新打开画布"));});
    return {
      update(next:boolean){value=next;control?.render(value);},
      destroy(){mounted=false;control?.destroy();}
    };
  }
  let editing=$state.raw<TextItem|null>(null), previous:TextItem|null=null, draft=$state(''), editor=$state<HTMLTextAreaElement>(null!);
  let mathReady=$state(false);
  let documents=$state.raw<DocumentItem[]>([]), filesOpen=$state(false), selectedPdf=$state(''), busy=$state(''), attachment=$state<HTMLInputElement>(null!);
  let clipboardTarget=$state<HTMLDivElement>(null!),restoreClipboardFocus=()=>{};
  let mediaLayer=$state.raw<ReturnType<typeof MediaLayer>>();
  let reading=$state(''),reader=$state.raw<ReturnType<typeof BookReader>>();
  const activeBook=$derived(documents.find(d=>d.id===reading && d.kind==='epub'));
  const paperDocuments=$derived(activeBook?documents.filter(d=>d!==activeBook):documents);
  let bookInk=$state.raw<Stroke[]>([]);
  function refreshAnnotations(){bookInk=Array.from(engine.scene.bookInk.values());}
  function progressKey(id:string){return scoped('miles-write-reading:'+board+':'+id);}
  function progress(id:string){
    try{return Number(localStorage.getItem(progressKey(id)))||1;}catch{return 1;}
  }
  function rememberPage(id:string,page:number){
    try{localStorage.setItem(progressKey(id),String(page));}catch{}
  }
  function fitMedia(box:import('../ink/ink').Box){
    const w=canvas.clientWidth,h=canvas.clientHeight,c=engine.camera;
    if((box.right-c.x)*c.zoom<=w-84 && (box.bottom-c.y)*c.zoom<=h-100 &&
       (box.x-c.x)*c.zoom>=8 && (box.y-c.y)*c.zoom>=52)return;
    const zoom=Math.max(.125,Math.min(c.zoom,(w-115)/(box.right-box.x),(h-190)/(box.bottom-box.y)));
    engine.camera={x:(box.x+box.right-(w-58)/zoom)/2,y:(box.y+box.bottom-(h-34)/zoom)/2,zoom};
    engine.changed();
  }
  function openBook(doc:DocumentItem){
    if(reader && !reader.save())return;
    finishText();closePanels();leaveLasso();selecting=false;clearSelection();engine.finish();
    reading=doc.id;
    fitMedia(spreadFrame(doc).box);
  }
  let turns=$state.raw(new Map<string,number>());
  const fileFrames=$derived([...paperDocuments].reverse().map(doc=>visibleFrames(doc,turns.get(doc.id))));
  function pdfAt(point:Position){
    for(const frames of fileFrames){
      if(frames[0]?.doc.kind!=='pdf')continue;
      const hit=pageHit(frames,point);
      if(hit)return hit;
    }
  }
  let voicePanel=$state.raw<ReturnType<typeof VoicePanel>>(),voiceActive=$state(false);
  function saveVoice(item:DocumentItem,prior?:DocumentItem){
    if(!personalPaper || !loaded || disposed || switching || !validDocument(item) ||
       (prior && engine.scene.get(prior.id)!==prior))throw Error();
    checkAttachments(attachmentSize([...documents.filter(d=>d!==prior),item]));
    commit(prior?[prior]:[],[item]);
  }
  function addStroke(stroke:Stroke){
    if(voiceActive && stroke.tool!=='eraser')voicePanel?.markStroke(stroke.id);
    if(selected && !selecting)clearSelection();
    const point=stroke.points[0];
    let book=reader?.anchor(point);
    if(!book && !log){
      const hit=pdfAt(point);
      if(hit?.doc.pdfMode)book=pdfAnchor(hit);
    }
    add([book?{...stroke,book}:stroke]);
  }
  let clipboardTimer:ReturnType<typeof setTimeout>;
  let selecting=$state(false),selected=$state.raw<Block|null>(null),previewing=$state.raw<Block|null>(null);
  let blockControls=$state.raw<ReturnType<typeof BlockSelection>>(), selectButton=$state<HTMLButtonElement>();
  let lasso=$state(false), lassoStrokes=$state.raw<Stroke[]>([]);
  let inkPreview:{source:Stroke[];overlay:ReturnType<typeof previewInk>}|undefined;
  let previewBox=$state.raw<import('../ink/ink').Box>();
  function replayInkBounds(id:string){
    const stroke=engine.scene.bookInk.get(id),anchor=stroke?.book;
    if(!stroke || !anchor)return engine.scene.entries.get(id)?.box;
    const doc=documents.find(item=>item.id===anchor.id);
    if(!doc)return;
    if(doc.kind==='epub'){
      const first=reader?.currentPage();
      if(activeBook?.id!==doc.id || first===undefined || (anchor.page!==first && anchor.page!==first+1))return;
      return annotationBounds(stroke,spreadFrame(doc));
    }
    const frame=visibleFrames(doc,turns.get(doc.id)).find(item=>item.index+1===anchor.page);
    if(frame)return annotationBounds(stroke,pdfAnchor(frame));
  }
  const inkBox=$derived(lassoBounds(lassoStrokes));
  const groupedInk=$derived(!!lassoStrokes[0]?.group && lassoStrokes.every(s=>s.group===lassoStrokes[0].group));
  const activeSlot=$derived(filesOpen ? tools.length : lasso?tools.length+2 : selecting?tools.length+(temporary?0:1):tools.findIndex(t=>t.id===tool));
  let cue=$state.raw<InkCue|null>(null);
  let assistantPanel=$state.raw<ReturnType<typeof import('../assistant/AssistantPanel.svelte').default>>();
  let assistant=$state.raw<{object:BoardChat;origin:Anchor & {scale:number};capture:Promise<{image:string;version:string}>|undefined;auto:boolean;restore:boolean;focusId?:string}|null>(null);
  // A new or recalled chat must leave its close and resize controls clear of the toolbar.
  function boardViewport(){
    const toolbar=assistButton?.closest('aside');
    const board=canvas.parentElement!;
    const edits=board.querySelector<HTMLElement>('.edits');
    const fps=board.querySelector<HTMLElement>('.frame-readout');
    const bottom=fps && fps.offsetTop>canvas.clientHeight/2 ? fps : edits;
    return {width:toolbar?.offsetLeft ?? canvas.clientWidth,height:bottom?.offsetTop || canvas.clientHeight};
  }
  function positionChat(object:BoardChat,commit:boolean){
    if(!assistant || object.id!==assistant.object.id)return;
    assistant={...assistant,object};
    if(commit)saveChat(board,object);
  }
  function captureVersion(){return [revision,reading,reader?.currentPage(),...turns.values(),canvas.clientWidth,canvas.clientHeight,camera.x,camera.y,camera.zoom].join('/');}
  function closeAssistant(){
    assistant=null;
    saveChat(board,null);
    assistButton?.focus({preventScroll:true});
  }
  async function captureBoard(){
    const version=captureVersion();
    const image=await snapshot(engine.scene,{...engine.camera},canvas.clientWidth,canvas.clientHeight,reader?.capture(),turns);
    return {image,version};
  }
  function assistantView(focusId?:string):AssistantView{
    const {x,y,zoom}=engine.camera,activeBoard=board,thread=assistant?.object.id;
    return {scene:engine.scene,turns,reading,page:reader?.currentPage(),selected:selected?.id??focusId,
      view:{x,y,right:x+canvas.clientWidth/zoom,bottom:y+canvas.clientHeight/zoom},
      current:()=>loaded && !log && !disposed && !switching && board===activeBoard && assistant?.object.id===thread};
  }
  function locate({id,page}:Source){
    const item=engine.scene.get(id);
    if(!item || !assistant || !loaded || switching || log || disposed || placement || engine.active || previewing)return false;
    let box:import('../ink/ink').Box;
    if(item.tool==='document'){
      if(item.kind==='epub'){
        if(reader && !reader.save())return false;
        if(reading===id)reader?.go(page);
        else{rememberPage(id,page);openBook(item);}
        box=spreadFrame(item).box;
      }else{
        const frame=pageFrames(item)[item.kind==='video'?0:page-1];
        if(!frame)return false;
        if(item.pdfMode==='flip')goToPage(item,page-1);
        box=frame.box;
      }
    }else if(item.tool==='text')box=blockBox(item);
    else return false;
    // Bring the conversation with the source. On narrow screens put the page above it.
    const chat=assistant.object,{width,height}=boardViewport();
    const stacked=width<chat.width+290;
    const size=Math.max(.42,Math.min(1,(width-28)/chat.width,(height-76)*(stacked ? .55 : 1)/chat.height));
    const left=width-chat.width*size-14,top=height-chat.height*size-14;
    const w=Math.max(64,(stacked?width:left)-28),h=Math.max(64,(stacked?top:height)-76);
    const zoom=Math.max(.125,Math.min(1.25,w/(box.right-box.x),h/(box.bottom-box.y)));
    const x=(box.x+box.right-(w+28)/zoom)/2,y=(box.y+box.bottom-(h+124)/zoom)/2;
    engine.camera={x,y,zoom};
    positionChat({...chat,x:x+(stacked?(width-chat.width*size)/2:left)/zoom,y:y+(stacked?top:Math.max(64,top/2))/zoom,scale:size/zoom},true);
    engine.changed();
    return true;
  }
  function applyEdit({before,after}:PendingEdit){
    if(!assistant || temporary || readonly || log || switching || busy || placement || editing || previewing || engine.active ||
      before.id!==after.id || before.tool!==after.tool || (reading===before.id && reader && !reader.save()))return false;
    return changeBlock(before,after);
  }
  function chooseSelection(){
    finishText();closePanels();leaveLasso();engine.finish();engine.hide();flushSync(()=>{selecting=true;});
    canvas.focus({preventScroll:true});
  }
  function chooseLasso(){
    if(!loaded || temporary || log)return;
    if(lasso){leaveLasso();return;}
    finishText();clearSelection();closePanels();engine.finish();engine.hide();cue=null;
    selecting=false;lasso=true;
  }
  function selectedInk(ids:string[]){
    lassoStrokes=ids.map(id=>engine.scene.get(id)).filter((item):item is Stroke=>isStroke(item) && item.tool!=='eraser');
  }
  function inkSelect(points:Position[]){
    selectedInk(selectInk(engine.scene,points));
    if(lassoStrokes.length)clearSelection();
  }
  function replaceInk(before:Stroke[],after:Stroke[]){
    for(const stroke of before)engine.setStroke(stroke,false);
    for(const stroke of after)engine.setStroke(stroke,true);
  }
  function stopInkPreview(){
    if(!inkPreview)return;
    inkPreview.overlay.layer.remove();
    replaceInk([],lassoStrokes);previewBox=undefined;
    inkPreview=undefined;
    if(remotePending)queueMicrotask(()=>{if(!disposed)void sync().catch(()=>{});});
  }
  function clearLasso(){stopInkPreview();lassoStrokes=[];}
  function leaveLasso(){clearLasso();lasso=false;}
  function commitInk(before:Stroke[],after:Stroke[]){
    if(after.every((stroke,i)=>sameStroke(before[i],stroke)))return;
    try{validateBackup({format:'miles-write',version:4,strokes:after});}
    catch{message(tr('无法在此位置移动或缩放笔迹'));return;}
    commit(before,after);
  }
  function transformSelection(change:InkTransform|null,commit=false){
    if(!change){stopInkPreview();return;}
    if(!lassoStrokes.length)return;
    const source=inkPreview?.source ?? prepareMove(engine.scene,lassoStrokes);
    if(commit){stopInkPreview();commitInk(lassoStrokes,transformInk(source,change));return;}
    if(!inkPreview){
      const overlay=previewInk(source,inkBox!,canvas);
      inkPreview={source,overlay};replaceInk(lassoStrokes,[]);
    }
    previewBox=inkPreview.overlay.move(change,camera);
  }
  function groupInk(){
    if(lassoStrokes.length<2 && !groupedInk)return;
    const group=groupedInk?undefined:crypto.randomUUID();
    const before=lassoStrokes;
    commitInk(before,before.map(stroke=>({...stroke,group})));
  }
  function clearSelection(){
    blockControls?.finishCell();
    if(previewing && selected)previewBlock(selected,null);
    selected=null;
  }
  function previewBlock(before:Block,after:Block|null){
    if(disposed || selected?.id!==before.id)return;
    const current=engine.scene.get(before.id);
    if(!current || (current!==before && current!==previewing))return;
    if(!after && !previewing)return;
    engine.setStroke(current,false);engine.setStroke(after??before,true);previewing=after;
    if(before.tool==='document')refreshDocuments();
    if(!after && remotePending)queueMicrotask(()=>{if(!disposed)void sync().catch(()=>{});});
  }
  function changeBlock(before:Target,after:Target|null){
    if(log || !loaded || disposed || engine.scene.get(before.id)!==before){message(tr("这个块已更新，请重新选择"));return false;}
    const put=after?[after]:[];
    const remove:Item[]=[before];
    if(!after && before.tool==='document' && (before.kind==='epub' || before.kind==='pdf'))remove.push(...bookInk.filter(s=>s.book?.id===before.id));
    commit(remove,put);
    if(!after)canvas.focus({preventScroll:true});
    return true;
  }
  function editSelected(){
    if(selected?.tool==='text'){
      const item=selected;startText(item,item);
    }else blockControls?.edit();
  }
  function openAssistant(anchor:Anchor,auto:boolean,mark?:Stroke,existing?:BoardChat){
    if(temporary || !loaded || assistant || busy || placement || switching || previewing)return;
    const focusId=selected?.id;
    finishText();clearSelection();leaveLasso();closePanels();engine.hide();cue=null;
    if(mark && engine.scene.get(mark.id)){
      history.consumeMark(mark);apply([mark],[]);
    }
    const capture=log?undefined:captureBoard();
    void capture?.catch(()=>{}); // The panel handles capture errors after its module loads.
    const c=engine.camera;
    const object=existing ?? placeChat(c,anchor,boardViewport());
    assistant={object,focusId,origin:{x:c.x+anchor.x/c.zoom,y:c.y+anchor.y/c.zoom,scale:1/c.zoom},auto,capture,restore:!!existing};
    if(!existing)saveChat(board,object);
  }
  async function insertOutput(output:string|DocumentItem){
    const {placeOutput,outputBounds}=await import('../assistant/assistant-output');
    await prepareMath([output])?.catch(()=>{});
    if(log || disposed || switching || !loaded)throw Error(tr("当前画板不可用"));
    const chat=assistant && chatBounds(assistant.object);
    let item=placeOutput(engine.scene,engine.camera,canvas.clientWidth,canvas.clientHeight,sizes.text,colors.text,output,chat);
    if(item.tool==='text' && item.text.length>16000){
      const items:TextItem[]=[];
      const source=item.text,formulas=[...mathSpans(source)];
      let start=0,y=item.y;
      while(start<source.length){
        const limit=Math.min(source.length,start+16000);
        const newline=source.lastIndexOf('\n',limit-1)+1;
        let end=limit===source.length || newline<=start?limit:newline;
        const formula=formulas.find(span=>span.start<end && end<span.end);
        if(formula && formula.end<=limit)end=formula.end;
        else if(formula && formula.start>start)end=formula.start;
        const block:TextItem={...item,id:newId(),y,text:source.slice(start,end)};
        items.push(block);start=end;y=layoutText(block).box.bottom+8;
      }
      add(items);item=items[0];
    }else add([item]);
    const bounds=outputBounds(item);
    const {x,y,right,bottom}=chat?union(bounds,chat):bounds,w=canvas.clientWidth,h=canvas.clientHeight;
    const zoom=Math.max(.125,Math.min(camera.zoom,(w-48)/Math.max(1,right-x),(h-84)/Math.max(1,bottom-y)));
    const showX=Math.min(x-24/zoom,Math.max(camera.x,right-(w-24)/zoom));
    const showY=Math.min(y-60/zoom,Math.max(camera.y,bottom-(h-24)/zoom));
    engine.camera={x:showX,y:showY,zoom};engine.changed();
    if(editableBlock(item)){selecting=true;selected=item;}else selected=null;
  }
  function openFromToolbar(){
    const r=assistButton.getBoundingClientRect();const at={x:r.left+r.width/2,y:r.top+r.height/2};
    if(!assistant){openAssistant(at,false);return;}
    leaveLasso();
    const next=cameraForChat(assistant.object,engine.camera,boardViewport());
    if(next!==engine.camera){engine.camera=next;engine.changed();}
    assistantPanel?.focusFrame();
  }
  function refreshDocuments(){documents=[...engine.scene.documents.values()].sort((a,b)=>a.id.localeCompare(b.id));}
  let nameTimer:ReturnType<typeof setTimeout>,naming:AbortController|undefined;
  const namingKey=()=>scoped('miles-write-pending-name-'+board);
  let namingEligible=false;
  const newFiles=new Set<string>();
  function needsName(){
    if(temporary || log || titles[board])return;
    namingEligible=true;attempted.clear();
    try{localStorage.setItem(namingKey(),'yes');}catch{}
  }
  const attempted=new Set<string>();
  $effect(()=>{if(!autoNaming)naming?.abort();});
  function scheduleNames(){
    if(temporary || ((!namingEligible || titles[board]) && !newFiles.size) || !loaded || log || disposed || (autoNaming && (role==='offline' || !navigator.onLine)))return;
    clearTimeout(nameTimer);
    nameTimer=setTimeout(()=>{void autoName();},2600);
  }
  function unnamedFile(doc:DocumentItem){return (doc.kind==='image' || doc.kind==='pdf') && genericName(doc.name);}
  async function nameFromContent(doc:DocumentItem|undefined,signal:AbortSignal){
    const revisionAtStart=revision;
    const result=await summarizeBoard(engine.scene,documents,doc,signal,()=>!!autoNaming);
    if(signal.aborted || disposed || (doc && !engine.scene.documents.has(doc.id)))return;
    if(revision!==revisionAtStart){attempted.delete('board');scheduleNames();return true;}
    if(doc && db && result.file && unnamedFile(doc)){
      await flush();
      const current=engine.scene.documents.get(doc.id);
      if(current?.name===doc.name && !dirty.has(doc.id)){
        const ext=(doc.name || '').match(/\.(pdf|png|jpe?g|webp|avif|gif|heic|heif|bmp)$/i)?.[0] || (doc.kind==='pdf'?'.pdf':'');
        const name=result.file.replace(/\.(pdf|png|jpe?g|webp|avif|gif|heic|heif|bmp)$/i,'')+ext;
        if(await titleDocument(db,board,doc,name) && !disposed && engine.scene.documents.get(doc.id)?.name===doc.name){
          changed?.(board,[[doc.id,{...doc,name}]]);
          const renamed={...current,name};
          engine.setStroke(renamed,true);
          history.rename(renamed);
          revision++;refreshDocuments();channel?.postMessage([doc.id]);
        }
      }
    }
    const title=result.board?.trim();
    if(!signal.aborted && !disposed && title && !titles[board])await renameBoard?.(board,title);
    if(revisionAtStart===revision || title){namingEligible=false;try{localStorage.removeItem(namingKey());}catch{}}
  }
  async function autoName(){
    if(((!namingEligible || titles[board]) && !newFiles.size) || naming || disposed || log || !db || (autoNaming && !navigator.onLine))return;
    if(engine.active || editing || placement || switching || busy || previewing){scheduleNames();return;}
    if(!autoNaming){
      newFiles.clear();
      if(!titles[board] && namingEligible){
        const first=Array.from(engine.scene.entries.values()).find(({stroke})=>stroke.tool==='text')?.stroke;
        const title=(first?.tool==='text'?first.text.trim().split('\n')[0]:documents.find(d=>d.kind!=='recording' && !unnamedFile(d))?.name)?.trim().slice(0,60);
        if(title)try{
          await renameBoard?.(board,title);
          namingEligible=false;localStorage.removeItem(namingKey());
        }catch{/* Keep the pending title for a later edit. */}
      }
      return;
    }
    const doc=documents.find(d=>newFiles.has(d.id) && unnamedFile(d) && !attempted.has(d.id));
    const needsBoard=!titles[board] && !attempted.has('board') && (documents.length || engine.scene.entries.size);
    if(!doc && !needsBoard)return;
    const target=doc ?? currentDocument(engine,canvas,documents);
    if(doc){attempted.add(doc.id);newFiles.delete(doc.id);}
    if(needsBoard)attempted.add('board');
    const controller=new AbortController();naming=controller;
    try{
      if(await nameFromContent(target,controller.signal) && doc && engine.scene.documents.get(doc.id)?.name===doc.name){
        attempted.delete(doc.id);
        newFiles.add(doc.id);
      }
    }
    catch{
      // Keep a failed file queued but leave its attempt marked until reconnect.
      if(doc && engine.scene.documents.get(doc.id)?.name===doc.name)newFiles.add(doc.id);
    }
    finally{naming=undefined;if(doc)scheduleNames();}
  }
  let stopReveal=()=>{};
  let camera=$state.raw<Camera>({x:0,y:0,zoom:1}), status=$state(tr("正在打开")), note=$state('');
  let historyCount=$state(0), redoCount=$state(0), loaded=$state(false);
  let canvas=$state<HTMLCanvasElement>(null!), cursor:HTMLElement, assistButton=$state<HTMLButtonElement>(null!), docsButton=$state<HTMLButtonElement>(null!);
  let engine:Drawing, db:IDBDatabase|undefined, channel:BroadcastChannel|undefined;
  const history=new BoardHistory((undo,redo)=>{historyCount=undo;redoCount=redo;});
  const dirty=new Map<string,Item|null>();
  let writing:Promise<void>|undefined, disposed=false, remotePending=false, revision=0, viewTimer:ReturnType<typeof setTimeout>, noteTimer:ReturnType<typeof setTimeout>;
  function viewKey(){return log?'miles-write-release-view-'+newestRelease:scoped('miles-write-view-v1-'+board);}
  function message(text:string) {note=text;clearTimeout(noteTimer);noteTimer=setTimeout(()=>note='',4500);}
  function remember() {
    if(temporary)return;
    clearTimeout(viewTimer);
    viewTimer=setTimeout(saveView,200);
  }
  function currentView():BoardView{return {camera:engine.camera,tool,sizes,angle,colors,selectedPdf,...(colors.pencil===oldGraphite && {customGray:true})};}
  function restoreView(view:BoardView){
    engine.camera=view.camera;tool=view.tool;sizes=view.sizes;angle=view.angle;colors={...view.colors,pencil:pencilColor(view.colors.pencil,view.customGray)};selectedPdf=view.selectedPdf;
  }
  function saveView(){
    if(loaded && !temporary)try{localStorage.setItem(viewKey(),JSON.stringify({...currentView(),...(placement && {camera:placement.previousView,selectedPdf:placement.previousPdf})}));}catch{}
  }
  function select(t:Mode) {
    finishText();clearSelection();const wasSelecting=selecting || lasso;leaveLasso();selecting=false;stopReveal();panel=wasSelecting || tool!==t || !panel;tool=t;filesOpen=false;engine?.hide();remember();
  }
  function closePanels(){panel=false;filesOpen=false;stopReveal();}
  function finishSettings(){
    document.querySelector<HTMLButtonElement>('.tool[aria-controls="tool-options"][aria-expanded="true"]')?.focus({preventScroll:true});
    closePanels();
  }
  function chooseColor(color:string){if(tool!=='eraser' && validColor(color)){colors[tool]=color;remember();}}
  function fileAt(pos:Position):FileItem|undefined{
    const video=mediaLayer?.playingVideo();
    if(video && canTransformFile(video) && containsBlock(video,pos.x,pos.y))return video;
    if(activeBook && canTransformFile(activeBook) && reader?.anchor(pos))return activeBook;
    for(const frames of fileFrames){
      const hit=pageHit(frames,pos);
      if(hit)return canTransformFile(hit.doc)?hit.doc:undefined;
    }
  }
  function selectBlock(block:Block|null,pos:Position){
    const repeat=!!block && selected?.id===block.id;
    if(!repeat){clearSelection();flushSync(()=>{selected=block;});}
    if(isSheet(block))blockControls?.tap(pos.x,pos.y,repeat);
    else if(repeat && block?.tool==='text')startText(block,block);
  }
  function tapFile(pos:Position,id?:string){
    if(!loaded || readonly || placement || previewing)return false;
    const file=id?documents.find(d=>d.id===id):fileAt(pos);
    if(!file && !selecting && voicePanel?.replayAt(pos.x,pos.y))return true;
    if(!file || !canTransformFile(file)){
      if(selected)clearSelection();
      return false;
    }
    finishText();closePanels();clearLasso();engine.hide();
    if(file.voice && !selecting && !voiceActive){clearSelection();voicePanel?.open(file,true);return true;}
    selectBlock(file,pos);
    return true;
  }
  function editAt(pos:{x:number;y:number}){
    if(readonly)return;
    finishText();closePanels();engine.hide();
    let hit:TextItem|null=null;
    for(const entry of engine.scene.entries.values()){
      const {stroke,box}=entry;
      if(stroke.tool!=='text' || !contains(box,pos.x,pos.y,4))continue;
      if(containsBlock(stroke,pos.x,pos.y,4) && (!hit || hit.id.localeCompare(stroke.id)<0))hit=stroke;
    }
    if(selecting){
      const block=hit ?? fileAt(pos) ?? null;
      if(block?.tool==='document' && block.voice)voicePanel?.open(block);
      selectBlock(block,pos);return;
    }
    if(!hit && !log && !temporary && tapFile(pos))return;
    const item=hit ?? {id:newId(),tool:'text',...pos,width:Math.min(544,Math.max(96,canvas.clientWidth/camera.zoom-(pos.x-camera.x)-18/camera.zoom)),size:sizes.text,color:colors.text,text:''};
    startText(item,hit);
  }
  let draftSaved=false;
  function startText(item:TextItem,prior:TextItem|null){
    draftSaved=false;
    previous=prior;
    if(previous)engine.setStroke(previous,false);
    flushSync(()=>{editing=item;draft=displayedText(item);});
    editor.focus({preventScroll:true});
  }
  function inputText(){
    if(!editing)return;
    draft=editor.value;
    void prepareMath([draft])?.then(()=>{if(!disposed)mathReady=true;}).catch(()=>{});
    if(!temporary){
      draftSaved=true;
      dirty.set(editing.id,previous && draft===displayedText(previous)?previous:draft.trim() ? {...editing,text:draft} : null);
      void flush();
    }
  }
  function finishText(cancel=false){
    if(!editing)return;
    const before=previous, after=cancel || (before && draft===displayedText(before)) ? before : draft.trim() ? {...editing,text:draft} : null;
    const id=editing.id;editing=null;previous=null;
    if(after)engine.setStroke(after,true);
    if(selected?.id===id)selected=after;
    if(!cancel && before?.text!==after?.text){
      history.record(before?[before]:[],after?[after]:[]);revision++;needsName();scheduleNames();
    }
    if(!temporary && ((cancel && draftSaved) || before?.text!==after?.text || dirty.has(id))){dirty.set(id,after);void flush();}
    else if(remotePending)void sync().catch(()=>{});
  }
  function blockLabel(block:Block){
    if(block.tool==='text')return tr("已选择文字：")+displayedText(block).slice(0,36);
    return (block.kind==='image'?tr("已选择图片："):isSheet(block)?tr("已选择表格："):'')+block.name;
  }
  let gridZoom=$state(1);
  let browserFps=$state<number>(),navigationFps=$state<number>(),writingFps=$state<number>();
  onMount(()=>{
    if(recording && !temporary && !log)return watchRates((key,value)=>{
      if(key==='frameFps')browserFps=value;
      else if(key==='writingFps')writingFps=value;
      else navigationFps=value;
    });
  });
  function moved(c:Camera,moving=false) {
    if(c.x!==camera.x || c.y!==camera.y || c.zoom!==camera.zoom)camera=c;
    if(!moving || c.zoom<gridZoom*.8 || c.zoom>gridZoom*1.25)gridZoom=c.zoom;
    if(loaded)remember();
  }
  function reopenHistory(items:Item[]){
    history.reopen(log?items.filter(item=>!item.id.startsWith(releasePrefix)):items);
  }
  function commit(before:Item[],after:Item[]){
    history.record(before,after);
    apply(before,after);
  }

  function apply(remove:Item[],put:Item[]) {
    revision++;
    for(const s of remove){engine.setStroke(s,false);if(!temporary)dirty.set(s.id,null);}
    for(const s of put){engine.setStroke(s,true);if(!temporary)dirty.set(s.id,s);}
    if(remove.some(s=>isStroke(s) && s.book) || put.some(s=>isStroke(s) && s.book))refreshAnnotations();
    if(reading && !engine.scene.documents.has(reading))reading='';
    if(remove.some(s=>s.tool==='document') || put.some(s=>s.tool==='document'))refreshDocuments();
    if(selected && !editing){
      const current=engine.scene.get(selected.id);selected=editableBlock(current)?current:null;
    }
    if(lassoStrokes.length)selectedInk(lassoStrokes.map(s=>s.id));
    if(!temporary){void flush();scheduleNames();}
  }
  function flush() {
    if(writing || !dirty.size)return writing;
    if(!db && !journal){status=tr("仅在内存 · 请导出");return;}
    status=tr("保存中");
    writing=persist();return writing;
  }
  async function persist(){
    try {
      while(dirty.size){
        const batch=[...dirty];
        if(journal)await journal.write(batch);else await saveChange(db!,batch,board);
        if(!journal && board>0)changed?.(board,batch);
        for(const [id,item] of batch)if(dirty.get(id)===item)dirty.delete(id);
        channel?.postMessage(batch.map(([id])=>id));
      }
      status=journal?tr("已同步"):tr("已存本机");
    }catch(err){status=journal?((err as Error).message+tr(" · 请导出")):tr("保存失败 · 请导出");}
    finally{writing=undefined;if(remotePending && !editing && !dirty.size)void sync().catch(()=>{});}
  }
  function add(items:Item[]){if(items.length){needsName();for(const item of items)if(item.tool==='document' && unnamedFile(item))newFiles.add(item.id);commit([],items);}}
  function updateBook(book:DocumentItem,notes:NonNullable<DocumentItem['notes']>){
    if(log || !loaded || disposed || engine.scene.get(book.id)!==book)return false;
    const updated={...book,notes};
    try{checkAttachments(attachmentSize(documents.map(doc=>doc===book?updated:doc)));}
    catch{return false;}
    commit([book],[updated]);
    return true;
  }
  function undo(){
    if(engine?.active || previewing || inkPreview)return;
    finishText();
    const change=history.undo();
    if(change)apply(change.after,change.before);
  }
  function redo(){
    if(engine?.active || previewing || inkPreview)return;
    finishText();
    const change=history.redo();
    if(change)apply(change.before,change.after);
  }
  let readingChanges=false,queuedIds=new Set<string>(),fullRead=false;
  function incoming(ids?:unknown){
    if(Array.isArray(ids))for(const id of ids)queuedIds.add(id);
    else fullRead=true;
    if(!readingChanges)void sync(queuedIds).catch(()=>{remotePending=true;fullRead=true;});
  }
  async function sync(subset?:Set<string>){
    if(readingChanges){remotePending=true;if(!subset)fullRead=true;return;}
    readingChanges=true;
    const ids=fullRead || remotePending?undefined:subset;
    fullRead=false;queuedIds=new Set();
    try{await reconcile(ids);}
    finally{
      readingChanges=false;
      if(!disposed && (queuedIds.size || fullRead))incoming([]);
    }
  }
  async function reconcile(subset?:Set<string>) {
    if((!db && !journal) || !loaded || editing || previewing || inkPreview || dirty.size || engine.active) {remotePending=true; return;}
    remotePending=false;
    const rev=revision, rows=journal?await journal.read():await readNotebook(db!,board,subset);
    await prepareMath(rows)?.catch(()=>{});
    if(disposed)return;
    if(rev!==revision || editing || previewing || inkPreview || dirty.size) {remotePending=true; if(!editing && !previewing && !inkPreview && !dirty.size) void sync().catch(()=>{}); return;}
    const ids=new Set(rows.map(s=>s.id));
    const changed=new Set<string>();
    for(const old of subset?Array.from(subset,id=>engine.scene.get(id)):engine.scene.all())if(old && !ids.has(old.id)){engine.setStroke(old,false);changed.add(old.id);}
    for(const s of rows){
      const old=engine.scene.get(s.id);
      if(!log && old?.tool==='document' && s.tool==='document' && old.name!==s.name)history.rename(s);
      if(!log && editableBlock(old) && editableBlock(s)){
        if(sameBlock(old,s))continue;
        engine.setStroke(old,false);changed.add(s.id);
      }
      else if(isStroke(old) && isStroke(s)){
        if(sameStroke(old,s))continue;
        engine.setStroke(old,false);changed.add(s.id);
      }
      else if(old && ((old.tool==='document' && s.tool==='document' && old.pdfMode!==s.pdfMode) || (journal && old!==s) || (old.tool==='text' && s.tool==='text' && old.text!==s.text))){engine.setStroke(old,false);changed.add(s.id);}
      else if(!old)changed.add(s.id);
      engine.setStroke(s,true);
    }
    history.discardConflicts(changed);
    if(selected && changed.has(selected.id)){
      const latest=engine.scene.get(selected.id);selected=editableBlock(latest)?latest:null;
    }
    if(lassoStrokes.some(stroke=>changed.has(stroke.id)))clearLasso();
    if(changed.size)revision++;
    if(changed.size || !subset){
      refreshAnnotations();
      if(reading && !engine.scene.documents.has(reading))reading='';
      if(!subset || rows.some(item=>item.tool==='document') || documents.some(doc=>changed.has(doc.id)))refreshDocuments();
      if(changed.size)engine.changed();
    }
    if(journal)status=tr("已同步");
  }
  function exportFile() {
    if(!loaded || busy || switching || placement || previewing || inkPreview)return;
    try {
      finishText();clearSelection();engine.finish();
      if(reader && !reader.save())return;
      const blob=boardFile(engine.scene.all(),currentView());
      download(blob,(log?tr("画布更新记录-"):tr("手写画布-"))+new Date().toISOString().slice(0,10)+'.mileswrite');
      filesOpen=false;
    } catch(err){message((err as Error).message || tr("无法导出画板文件"));}
  }
  async function importBoard(f:File) {
    if(readonly || !loaded || busy || switching || placement)return;
    clearLasso();busy=tr("正在导入画板文件");
    try {
      const {items:all,view}=await readBoardFile(f);
      if(log && all.some(item=>item.tool==='document' && item.voice))throw Error(tr('录音仅限个人画板'));
      await prepareMath(all)?.catch(()=>{});
      if(disposed)return;
      finishText();engine.finish();
      const empty=!engine.scene.entries.size && !engine.scene.documents.size;
      const items=all.filter(s=>!engine.scene.get(s.id));
      checkAttachments(attachmentSize(documents)+attachmentSize(items));
      if(empty && view){
        reopenHistory(items);apply([],items);restoreView(view);engine.changed();saveView();
      } else {
        add(items);
        if(items.length){
          const first=items[0],p=first.tool==='text' || first.tool==='document'?first:first.points[0],z=engine.camera.zoom;
          engine.camera={x:p.x-canvas.clientWidth/(2*z),y:p.y-canvas.clientHeight/(2*z),zoom:z};engine.changed();
        }
      }
      closePanels();
      await flush();
      if(dirty.size){message(tr("画板仅在内存中，保存失败，请保留画板文件"));return;}
      message(empty && view?tr("已恢复画板 · ")+items.length+tr(" 个对象"):items.length?tr("已导入 ")+items.length+tr(" 个对象"):tr("这些内容已在画布中"));
    } catch(err){message(err instanceof SyntaxError?tr("无法识别这个画布文件"):(err as Error).message || tr("无法导入画板文件"));}
    finally{busy='';}
  }
  async function pasteFile(e:ClipboardEvent) {
    if(temporary || readonly || (e.target instanceof Element && e.target.closest('.assistant-frame')) || !loaded || busy || placement || switching || e.defaultPrevented || !e.clipboardData)return;
    const target=e.target,slot=target===clipboardTarget;
    if(!slot && target instanceof HTMLElement && (target.isContentEditable || target.closest('input, textarea, select')))return;
    const {types}=e.clipboardData;
    const link=clipboardLink(e.clipboardData),file=transferFile(e.clipboardData,link);
    const pdfLink=!!link && /\.pdf$/i.test(link.pathname);
    const clipboard=!file && e.isTrusted && (!types.length || pdfLink) && canReadClipboardPdf()?readClipboardPdf(link):undefined;
    if(!file && !clipboard && !pdfLink && !types.includes('text/uri-list'))return;
    e.preventDefault();
    if(slot)restoreClipboardFocus();
    try{
      const imported=await (file ?? clipboard);
      if(imported && !disposed)await importLocalFile(imported);
      else if(!disposed)message(tr("剪贴板中没有可读取的文件，请复制文件本身或选择「导入本机文件」"));
    }catch{if(!disposed)message(tr("无法读取剪贴板中的文件，请选择「导入本机文件」"));}
  }
  function importLocalFile(file:File){return /\.(mileswrite|json)$/i.test(file.name)?importBoard(file):openFile(file);}
  function attach(e:Event) {
    const input=e.currentTarget as HTMLInputElement,f=input.files?.[0];input.value='';
    if(f)void importLocalFile(f);
  }
  function setPdfMode(doc:DocumentItem,mode:PdfMode){
    if((doc.pdfMode??'single')===mode || !loaded || readonly || busy || engine.scene.get(doc.id)!==doc)return;
    finishText();clearSelection();engine.finish();
    const frames=visibleFrames(doc,turns.get(doc.id));
    const center={x:camera.x+canvas.clientWidth/(2*camera.zoom),y:camera.y+canvas.clientHeight/(2*camera.zoom)};
    const index=pageHit(frames,center)?.index??frames.reduce((best,frame)=>
      Math.abs(frame.box.y+frame.box.bottom-2*center.y)<Math.abs(best.box.y+best.box.bottom-2*center.y)?frame:best).index;
    const updated={...doc,pdfMode:mode,rotation:undefined};
    const before:Item[]=[doc],after:Item[]=[updated];
    if(!doc.pdfMode){
      // Older boards used absolute pen positions. Bind the original ink to
      // the page it started on before the first change in layout.
      const old:Stroke[]=[];
      for(const {stroke} of engine.scene.entries.values()){
        if(isStroke(stroke) && stroke.tool!=='eraser' && pdfAt(stroke.points[0])?.doc===doc)old.push(stroke);
      }
      before.push(...old);
      const anchored=prepareMove(engine.scene,old).map(s=>({...s,book:pdfAnchor(pageHit(frames,s.points[0])!)}));
      after.push(...anchored);
    }
    commit(before,after);
    goToPage(updated,index,true);
  }
  function goToPage(doc:DocumentItem,index:number,fit=false){
    const frame=pageFrames(doc)[index];
    if(!frame)return;
    if(doc.kind==='pdf')selectedPdf=doc.id;
    finishText();closePanels();engine.hide();
    const w=canvas.clientWidth,h=canvas.clientHeight;
    if(doc.pdfMode==='flip'){
      turns=new Map(turns).set(doc.id,index-index%2);
      rememberPage(doc.id,index+1);
      if(!fit)return;
    }
    let b=doc.id===reading?spreadFrame(doc).box:frame.box;
    if(fit && (doc.pdfMode==='double' || doc.pdfMode==='flip')){
      const pair=pageFrames(doc).slice(index-index%2,index-index%2+2);
      b=pair.reduce((box,item)=>union(box,item.box),b);
    }
    const width=b.right-b.x,height=b.bottom-b.y;
    const zoom=fit ? Math.max(.125,Math.min(1,(w-112)/width,(h-64)/height)) : engine.camera.zoom;
    engine.camera={x:b.x+(width-w/zoom)/2,y:b.y+(height-h/zoom)/2,zoom};
    engine.changed();
  }
  let highlight=$state.raw<Box>(),highlightTimer:ReturnType<typeof setTimeout>;
  function focusHit(found:Hit){
    if(!found.id)return;
    const item=engine.scene.get(found.id);
    if(!item)return;
    let box=found.box;
    if(item.tool==='document'){
      const index=Math.max(0,(found.page??1)-1);
      if(item.kind==='epub'){
        rememberPage(item.id,index+1);openBook(item);return;
      }
      const frame=pageFrames(item)[index];
      if(!frame)return;
      goToPage(item,index,true);
      box=frame.box;
      const r=found.region;
      if(r){
        const {x,y}=frame.rect,{width,height}=frame.page;
        const sx=found.kind==='ink'?width/640:width,sy=found.kind==='ink'?sx:height;
        box=rotatedBounds(item,{x:x+r.x*sx,y:y+r.y*sy,right:x+r.right*sx,bottom:y+r.bottom*sy});
      }
    }else if(item.tool==='text')box=blockBox(item);
    if(!box)return;
    const w=canvas.clientWidth,h=canvas.clientHeight;
    const zoom=Math.max(.125,Math.min(2,(w-84)/Math.max(1,box.right-box.x),(h-154)/Math.max(1,box.bottom-box.y)));
    engine.camera={x:(box.x+box.right-w/zoom)/2,y:(box.y+box.bottom-h/zoom)/2,zoom};
    engine.changed();highlight=box;
    highlightTimer=setTimeout(()=>highlight=undefined,2800);
  }
  let recognition=$state<HTMLDialogElement>(),transcript=$state(''),readingInk=$state(false);
  async function readSelection(){
    if(!search || readingInk || !inkBox)return;
    const original=lassoStrokes;
    readingInk=true;
    try{
      const value=await search.recognize(prepareMove(engine.scene,original));
      if(disposed || !search || original!==lassoStrokes)return;
      if(!value){message(tr('没有识别到文字'));return;}
      transcript=value;recognition?.showModal();
    }catch{message(tr('暂时无法识别，请在设置中检查本机搜索'));}
    finally{readingInk=false;}
  }
  function insertTranscript(){
    if(!inkBox || !transcript.trim())return;
    const {x,bottom,right}=inkBox;
    const text:TextItem={id:newId(),tool:'text',x,y:bottom+14,width:Math.max(220,Math.min(760,right-x)),
      text:transcript.trim(),size:sizes.text,color:colors.text};
    recognition?.close();leaveLasso();add([text]);selecting=true;selectBlock(text,text);
  }
  async function copyTranscript(){
    try{await navigator.clipboard.writeText(transcript);recognition?.close();message(tr('已复制文字'));}
    catch{recognition?.querySelector('textarea')?.select();message(tr('请手动复制选中文字'));}
  }
  function toggleFiles(){
    stopInkPreview();
    finishText();clearSelection();stopReveal();panel=false;filesOpen=!filesOpen;
  }
  async function switchTo(target:number|'new'|'settings'|'home'|DocumentItem){
    if(voiceActive){message(tr('请先停止并保存录音'));return;}
    if(switching || placement || (typeof target!=='object' && (target===board || busy)))return;
    switching=true;
    try{
      if(reader && !reader.save())return;
      finishText();clearLasso();engine.finish();await flush();
      if(dirty.size)throw Error(tr("当前画板尚未保存，请先导出备份"));
      closePanels();saveView();
      if(typeof target==='number' || target==='settings' || target==='home')selectBoard?.(target);
      else await createBoard?.(target==='new'?undefined:target);
    }catch(err){message((err as Error).message || tr("无法打开画板"));}
    finally{switching=false;}
  }
  function cancelPlacement(){
    if(!placement)return;
    engine.camera=placement.previousView;selectedPdf=placement.previousPdf;
    placement=null;engine.changed();docsButton.focus({preventScroll:true});
  }
  function placeDocument(doc:DocumentItem){
    if(!placement || disposed)return;
    mediaLayer?.stop();
    if(placement.newBoard){
      const {previousView,previousPdf}=placement;
      placement=null;engine.camera=previousView;selectedPdf=previousPdf;engine.changed();
      void switchTo(doc);return;
    }
    placement=null;arriving=doc.id;clearTimeout(arrivalTimer);
    arrivalTimer=setTimeout(()=>arriving='',240);
    add([doc]);
    if(doc.pdfMode==='double' || doc.pdfMode==='flip')goToPage(doc,0,true);
    message(tr("已添加 ")+doc.name);docsButton.focus({preventScroll:true});
  }
  async function openFile(f:File) {
    if(readonly || disposed || !loaded || busy || placement || switching)return;
    if(log && f.size>40*1024*1024){message(tr("共享日志中的文件最多 40 MB，请在个人画板导入大文件"));return;}
    finishText();busy=tr("正在打开文件");
    try{
      const d=await importDocument(f,msg=>busy=msg);
      if(log && (d.kind==='epub' || d.kind==='video'))throw Error(tr('视频和电子书请导入个人画板'));
      const chooseDestination=!log && (d.kind==='pdf' || isMedia(d));
      let newBoard=false;
      if(chooseDestination){
        closePanels();engine.hide();note='';
        busy=tr("正在选择画板");
        const picker=controls ?? await loadingControls;
        if(!picker)throw Error(tr("画板选择器尚未就绪"));
        const {returnValue}=await picker.ask();
        if(returnValue==='new'){
          if(d.kind!=='epub' && d.kind!=='video' && d.kind!=='pdf'){await switchTo(d);return;}
          newBoard=true;
        }else if(returnValue!=='current'){docsButton.focus({preventScroll:true});return;}
      }
      const large=checkAttachments((newBoard?0:attachmentSize(documents))+attachmentSize([d]));
      const warning=tr('整板备份较大，将分段保存为一个文件，建议新建画板');
      if(large)message(warning);
      const zoom=Math.max(.125,Math.min(1,(canvas.clientWidth-104)/d.pages[0].width));
      d.x=camera.x+24/zoom;d.y=camera.y+24/zoom;
      const width=Math.max(...d.pages.map(p=>p.width)),height=pageFrames(d).at(-1)!.box.bottom-d.y;
      for(const other of newBoard?[]:[...documents].sort((a,b)=>a.x-b.x)){
        const bounds=pageFrames(other).reduce<import('../ink/ink').Box|undefined>((b,f)=>union(b,f.box),undefined)!;
        if(bounds.x<d.x+width+24 && bounds.right+24>d.x && bounds.y<d.y+height && bounds.bottom>d.y)d.x=bounds.right+24;
      }
      if(chooseDestination){
        placement={doc:d,previousView:{...engine.camera},previousPdf:selectedPdf,newBoard};
        goToPage(d,0,true);return;
      }
      if(d.kind==='pdf')selectedPdf=d.id;
      add([d]);engine.camera={x:d.x-24/zoom,y:d.y-24/zoom,zoom};engine.changed();
      closePanels();message(large?warning:tr("已打开 ")+d.name);
    }catch(err){message((err as Error).message || tr("无法导入文件"));}
    finally{busy='';}
  }
  async function saveDocument(d:DocumentItem){
    if(busy)return;
    finishText();busy=tr("正在准备导出");
    try{
      const {annotatedPdf}=await import('../documents/export-documents');
      download(await annotatedPdf(d,engine.scene.all(),text=>busy=text),d.name.replace(/\.pdf$/i,'')+tr("-批注.pdf"));
    }catch(err){message((err as Error).message || tr("无法导出文件"));}
    finally{busy='';}
  }
  function key(e:KeyboardEvent) {
    if(recognition?.open)return;
    if(e.target instanceof Element && e.target.closest('.book-reader,.board-media'))return;
    if(readonly || busy || placement || switching || previewing || (e.target instanceof Element && e.target.closest('.assistant-frame,.board-controls,[data-glass-popup],.plain-options')) || e.isComposing || e.keyCode===229)return;
    if((e.target as HTMLElement)?.closest('.cell textarea'))return;
    if(e.target instanceof HTMLTextAreaElement){
      if(e.key==='Escape' || (e.key==='Enter' && (e.metaKey || e.ctrlKey))){e.preventDefault();finishText(e.key==='Escape');}
      return;
    }
    if(e.key==='Escape' && panel){finishSettings();return;}
    if(e.key==='Escape' && filesOpen){closePanels();return;}
    if(!loaded || (e.target instanceof HTMLElement && (e.target.isContentEditable || e.target.closest('input, select'))))return;
    if(!temporary && (e.metaKey || e.ctrlKey) && !e.altKey && !e.shiftKey && e.key.toLowerCase()==='v'){
      // Safari exposes file attachments to editable paste targets.
      const previous=document.activeElement;
      clipboardTarget.focus({preventScroll:true});
      restoreClipboardFocus=()=>{
        clearTimeout(clipboardTimer);
        if(document.activeElement!==clipboardTarget)return;
        if(previous instanceof HTMLElement && previous!==document.body)previous.focus({preventScroll:true});
        if(document.activeElement===clipboardTarget)clipboardTarget.blur();
      };
      clipboardTimer=setTimeout(restoreClipboardFocus,750);
      return;
    }
    if((e.metaKey||e.ctrlKey) && e.key.toLowerCase()==='z'){e.preventDefault();e.shiftKey?redo():undo();return;}
    if(e.metaKey||e.ctrlKey||e.altKey)return;
    if(!log && e.key.toLowerCase()==='v'){chooseSelection();return;}
    if(!temporary && !log && e.key.toLowerCase()==='l'){chooseLasso();return;}
    if(lasso && !selected && e.key==='Escape'){if(lassoStrokes.length)clearLasso();else leaveLasso();return;}
    if((selecting || selected) && !filesOpen && !panel){
      if(e.key==='Escape'){clearSelection();selectButton?.focus();return;}
      if(selected && (e.key==='Delete' || e.key==='Backspace')){e.preventDefault();changeBlock(selected,null);return;}
      if(selecting && e.target===canvas){
        if(selected && (e.key==='Enter' || e.key==='F2')){e.preventDefault();editSelected();return;}
        if(e.key==='ArrowRight' || e.key==='ArrowLeft'){
          e.preventDefault();
          const blocks=engine.scene.all().filter(editableBlock);
          if(!blocks.length)return;
          const i=blocks.findIndex(b=>b.id===selected?.id),step=e.key==='ArrowRight'?1:-1;
          selected=blocks[(i<0?(step>0?0:blocks.length-1):(i+step+blocks.length)%blocks.length)];
          const box=blockBox(selected);
          if(box.right<camera.x || box.x>camera.x+canvas.clientWidth/camera.zoom || box.bottom<camera.y || box.y>camera.y+canvas.clientHeight/camera.zoom){
            engine.camera={...camera,x:box.x-28/camera.zoom,y:box.y-70/camera.zoom};engine.changed();
          }
          return;
        }
      }
    }
    if(e.key.toLowerCase()==='p')select('pencil');
    if(e.key.toLowerCase()==='e')select('eraser');
    if(e.key.toLowerCase()==='h')select('marker');
    if(e.key.toLowerCase()==='t')select('text');
  }
  function policyRows(copy:NonNullable<typeof policyCopy>):TextItem[]{
    const available=canvas.clientWidth-76;
    const width=Math.min(620,Math.max(96,available-32));
    const x=Math.max(16,(available-width)/2);
    let y=policyHeader.getBoundingClientRect().bottom+26;
    function block(id:string,text:string,size:number,color:string){
      const item:TextItem={id:'000000000000000-policy-'+id,tool:'text',x,y,width,text,size,color};
      y=layoutText(item).box.bottom+9;
      return item;
    }
    const rows=[block('00-title',copy.title,30,'#202a37')];
    for(const [index,[heading,body]] of copy.sections.entries()){
      y+=16;
      const prefix=String(index+1).padStart(2,'0');
      rows.push(block(prefix+'-0-heading',heading,20,'#174e9b'));
      body.split('\n\n').forEach((paragraph,i)=>rows.push(block(prefix+'-'+(i+1)+'-body',paragraph,16,'#252831')));
    }
    return rows;
  }
  onMount(()=>{
    let gone=false,polling=false,initializing=false;
    if(log){if(role!=='offline')journal=new SharedJournal();resumeGlass=deferGlassDuringIntro();}
    engine=new Drawing(canvas,cursor,()=>readonly || selecting || lasso || tool==='text' ? null : {tool,size:sizes[tool],angle:angle*Math.PI/180,...(tool==='eraser'?{}:{color:colors[tool]}),...(tool==='pencil' && colors.pencil===oldGraphite && {customGray:true as const})},addStroke,moved,editAt,
      log || temporary?undefined:{cue:v=>{cue=v;if(v)void loadAssistant().catch(()=>{});},open:(v,mark)=>openAssistant(v,true,mark)},!!demo);
    engine.readonly=readonly;
    if(demo)engine.fingerWriting=fingerWriting=true;
    if(!temporary)try{engine.fingerWriting=fingerWriting=localStorage.getItem(fingerWritingKey)==='true';}catch{}
    engine.navigation.onPageSwipe=point=>{
      if(selecting || lasso || tool==='text' || placement || editing)return;
      if(reader?.anchor(point))return step=>reader?.turn(step);
      const hit=pdfAt(point);
      if(hit?.doc.pdfMode==='flip')return step=>{
        const next=hit.index-hit.index%2+step*2;
        if(next>=0 && next<hit.doc.pages.length)goToPage(hit.doc,next);
      };
    };
    if(!log && !temporary){
      engine.onFileTap=tapFile;
      engine.navigation.onFilePinch=(a,b)=>{
        if(!loaded || placement || editing || previewing)return;
        const file=fileAt(a);
        if(!file || fileAt(b)!==file)return;
        const keepSelection=selected?.id===file.id || selecting;
        if(selected && selected.id!==file.id)clearSelection();
        if(lassoStrokes.length)clearLasso();
        const resize=mediaTransform(file,a,b);
        selected=file;
        return {
          move:(first,second)=>previewBlock(file,resize(first,second)),
          end:commit=>{
            const next=previewing;
            previewBlock(file,null);
            if(commit && next && !sameBlock(file,next))changeBlock(file,next);
            if(!keepSelection)selected=null;
          }
        };
      };
    }
    if(log)engine.camera.zoom=Math.max(.25,Math.min(1,(canvas.clientWidth-78)/620));
    const paper=canvas.parentElement!;
    const dismiss=(e:Event)=>{
      if(e.target===canvas || (e.target instanceof Element && e.target.classList.contains('paper-grid'))){
        closePanels();
        finishReveal();
      }
    };
    paper.addEventListener('pointerdown',dismiss,true);paper.addEventListener('wheel',dismiss,true);
    const online=()=>{attempted.clear();scheduleNames();};
    if(!log && !temporary)window.addEventListener('online',online);
    if(!temporary)window.addEventListener('pagehide',saveEditor);
    function saveEditor(){blockControls?.finishCell();finishText();saveView();}
    if(!temporary)try {
      const cfg=JSON.parse(localStorage.getItem(viewKey()) || '{}'),defaults=currentView();
      restoreView(readView({...defaults,...cfg,sizes:{...defaults.sizes,...cfg.sizes},colors:{...defaults.colors,...cfg.colors}}));
    } catch {}
    engine.changed();
    function restorePublicPage(e:PageTransitionEvent){if(e.persisted)location.reload();}
    if(temporary){
      const rows=policyCopy?policyRows(policyCopy):demo!.items(canvas.clientWidth,canvas.clientHeight);
      for(const item of rows)engine.setStroke(item,true);
      status='';loaded=true;engine.changed();
      const shortcuts=demo?paper:window;
      shortcuts.addEventListener('keydown',key as EventListener);
      window.addEventListener('pageshow',restorePublicPage);
      return ()=>{
        disposed=true;shortcuts.removeEventListener('keydown',key as EventListener);window.removeEventListener('pageshow',restorePublicPage);
        paper.removeEventListener('pointerdown',dismiss,true);paper.removeEventListener('wheel',dismiss,true);
        clearTimeout(noteTimer);engine.dispose();
      };
    }
    async function refresh(){
      if(document.hidden || polling || gone)return;
      polling=true;
      try{if(!loaded){await initialize();return;}await flush();await sync();}
      catch{if(journal && !dirty.size)status=tr("共享日志连接中断，正在重试");}
      finally{polling=false;}
    }
    function beforeLeave(e:BeforeUnloadEvent){if(voiceActive || dirty.size){e.preventDefault();e.returnValue='';}}
    const cloudApplied=(event:Event)=>incoming((event as CustomEvent).detail);
    window.addEventListener('beforeunload',beforeLeave);window.addEventListener('write-cloud-applied',cloudApplied);
    window.addEventListener('keydown',key);document.addEventListener('visibilitychange',refresh);
    async function initialize(){
      if(initializing || gone)return;initializing=true;
      let rows:Item[]=[];
      try {
        if(journal){
          if(role==='admin')try{await journal.importLegacy();}catch{message(tr("旧日志暂未同步，下次打开会重试"));}
          rows=await journal.read();status=tr("已同步");
        }else{
          db=await openNotebook(log?'shared':false,board);if(gone){db.close();return;}
          if(!log && 'BroadcastChannel' in window){channel=new BroadcastChannel(scoped('miles-write-updates-'+board));channel.onmessage=e=>incoming(e.data);}
          rows=await readNotebook(db,board);status=log?tr("离线副本 · 只读"):tr("已存本机");
        }
        await prepareMath(rows)?.catch(()=>{});
      }catch(err){
        if(journal){status=(err as Error).message || tr("共享日志无法载入");resumeGlass();return;}
        status=tr("仅在内存 · 请导出");
      }finally{initializing=false;}
      if(gone)return;
      for(const s of rows)engine.setStroke(s,true);
      reopenHistory(rows);
      refreshDocuments();refreshAnnotations();
      turns=new Map(documents.filter(d=>d.pdfMode==='flip').map(d=>{
        const index=Math.max(0,Math.min(progress(d.id)-1,d.pages.length-1));
        return [d.id,index-index%2];
      }));
      loaded=true;
      if(personalPaper)engine.afterNextPaint(()=>{
        if(boardReveal==='loading')boardReveal='entering';
      });
      engine.changed();if(initialDoc){needsName();const file=documents.find(d=>d.id===initialDoc);if(file && unnamedFile(file))newFiles.add(file.id);}
      try{namingEligible=localStorage.getItem(namingKey())==='yes';}catch{}
      scheduleNames();
      const first=documents.find(d=>d.id===initialDoc);if(first)goToPage(first,0,true);
      if(hit && !log)focusHit(hit);
      else if(!log){
        const anchor={x:canvas.clientWidth-72,y:80};
        const object=readChat(board,engine.camera,anchor,boardViewport());
        if(object)openAssistant(anchor,false,undefined,object);
      }
      if(log)stopReveal=revealNotes(canvas,rows.filter((s):s is TextItem=>s.tool==='text' && s.id.startsWith(releasePrefix)),engine.camera,resumeGlass);
      if(remotePending)void sync().catch(()=>{});
    }
    void initialize();
    const timer=journal?setInterval(refresh,2000):undefined;
    return ()=>{clearTimeout(highlightTimer);clearInterval(timer);resumeGlass();window.removeEventListener('beforeunload',beforeLeave);disposed=true;gone=true;window.removeEventListener('write-cloud-applied',cloudApplied);clearTimeout(nameTimer);clearTimeout(clipboardTimer);naming?.abort();window.removeEventListener('online',online);clearTimeout(arrivalTimer);window.removeEventListener('keydown',key);document.removeEventListener('visibilitychange',refresh);
      window.removeEventListener('pagehide',saveEditor);paper.removeEventListener('pointerdown',dismiss,true);paper.removeEventListener('wheel',dismiss,true);stopReveal();
      engine.dispose();channel?.close();db?.close();clearTimeout(viewTimer);clearTimeout(noteTimer);};
  });
</script>

<svelte:window onpaste={pasteFile}/>
<svelte:element this={demo?'section':'main'} class:demo-board={!!demo} class:personal-paper={personalPaper} data-board-reveal={personalPaper ? boardReveal : undefined} onanimationend={e=>{if(e.animationName==='reveal-paper' && e.target===canvas)finishReveal();}} class:embedded-chat={!!assistant} inert={switching} aria-label={demo?.title ?? policyCopy?.title ?? (log?tr("更新日志"):tr("无限手写画布"))} style:--grid={(24*camera.zoom)+'px'} style:--gx={(-camera.x*camera.zoom)+'px'} style:--gy={(-camera.y*camera.zoom)+'px'}>
  <div class="paper-grid" aria-hidden="true" style:inset={-24*gridZoom+'px'} style:background-size={24*gridZoom+'px '+24*gridZoom+'px'}
    style:width={'calc(125% + '+48*gridZoom+'px)'}
    style:height={'calc(125% + '+48*gridZoom+'px)'}
    style:transform={'translate3d('+((-camera.x%24)*camera.zoom+(gridZoom-camera.zoom)*24)+'px,'+((-camera.y%24)*camera.zoom+(gridZoom-camera.zoom)*24)+'px,0) scale('+camera.zoom/gridZoom+')'}></div>
  <DocumentLayer documents={paperDocuments} {turns} ink={bookInk} {camera} {arriving} jump={goToPage}>
    {#if assistant}
      {#await loadAssistant() then module}<module.default bind:this={assistantPanel} {...assistant} {positionChat} panPaper={(x,y)=>engine.panBy(x,y)} {camera} historyOnly={log} {captureBoard} {captureVersion} {assistantView} {locate} {applyEdit} {insertOutput} closed={closeAssistant}/>
      {:catch}<button class="material" style:position="absolute" style:pointer-events="auto" style:left={assistant.object.x+'px'} style:top={assistant.object.y+'px'} onclick={closeAssistant}>{tr("助教未能载入，点此返回画布")}</button>{/await}
    {/if}
  </DocumentLayer>
  {#if activeBook}
    {#key activeBook.id}
      <BookReader bind:this={reader} doc={activeBook} {camera} ink={bookInk} update={updateBook} close={()=>reading=''}
        start={progress(activeBook.id)} remember={page=>rememberPage(reading,page)}/>
    {/key}
  {/if}
  <canvas class="paper" bind:this={canvas} class:ready={loaded} class:readonly class:typing={!selecting && tool==='text'} class:selecting tabindex={selecting || demo ? 0 : undefined} aria-label={selecting?tr("选择文字或表格，左右键切换块，回车编辑，Delete 删除。"):demo?.title ?? tr("无限画布，鼠标或笔书写，单指平移，双指缩放。")}></canvas>
  <div bind:this={cursor} class="nib-cursor" aria-hidden="true" hidden><i class="barrel-shadow"></i><i class="tip-outline"></i></div>
  {#if personalPaper && loaded}
    <VoicePanel bind:this={voicePanel} bind:active={voiceActive} {camera} {documents} save={saveVoice} notice={message} inkBox={replayInkBounds}/>
  {/if}
  {#if highlight}
    <div class="search-mark" aria-hidden="true" style:left={(highlight.x-camera.x)*camera.zoom-5+'px'} style:top={(highlight.y-camera.y)*camera.zoom-5+'px'}
      style:width={(highlight.right-highlight.x)*camera.zoom+10+'px'} style:height={(highlight.bottom-highlight.y)*camera.zoom+10+'px'}></div>
  {/if}
  {#if lasso && search && !log}
    <dialog class="transcript" bind:this={recognition} aria-label={tr('识别手写文字')}>
      <h2>{tr('识别手写文字')}</h2>
      <textarea aria-label={tr('识别结果')} bind:value={transcript} maxlength="16000" spellcheck="false"></textarea>
      <div>
        <button onclick={()=>recognition?.close()}>{tr('取消')}</button>
        <button onclick={copyTranscript} disabled={!transcript.trim()}>{tr('复制文字')}</button>
        <button onclick={insertTranscript} disabled={!transcript.trim() || transcript.length>16000}>{tr('插入文字')}</button>
      </div>
    </dialog>
  {/if}
  {#if lasso && !filesOpen && !placement && !assistant}
    <Lasso recognize={search?readSelection:undefined} {readingInk} {camera} box={previewBox ?? inkBox} count={lassoStrokes.length} grouped={groupedInk}
      select={inkSelect} clear={clearLasso} transform={transformSelection} group={groupInk}
      wheel={e=>engine.wheel(e)}/>
  {/if}
  {#if loaded && !log && !temporary}
    <MediaLayer bind:this={mediaLayer} {documents} {camera} {reading} {openBook} {fitMedia}/>
  {/if}
  {#if selected && !editing && !filesOpen && !placement && !assistant}
    {#key selected.id}<BlockSelection bind:this={blockControls} block={selected} previewItem={previewing} {selecting} spread={selected.id===reading?0:turns.get(selected.id)} {canvas} {camera} {mathReady} change={changeBlock} preview={previewBlock}
      editText={editSelected} {message} focusCanvas={()=>canvas.focus({preventScroll:true})}/>{/key}
  {/if}
  {#if editing}
    <div class="editor" onfocusout={e=>{if(!(e.relatedTarget instanceof Node && e.currentTarget.contains(e.relatedTarget)))finishText();}} style:left={(editing.x-camera.x)*camera.zoom+'px'} style:top={(editing.y-camera.y)*camera.zoom+'px'} style:width={editing.width+'px'} style:transform={`rotate(${editing.rotation??0}rad) scale(${camera.zoom})`} style:--font={editing.size+'px'} style:font-family={fontFamily}>
      <textarea aria-label={tr("编辑画布文字")} bind:this={editor} value={draft} oninput={inputText} maxlength="16000" spellcheck="false" style:color={editing.color} style:height={editorHeight({...editing,text:draft})+'px'}></textarea>
      <div class="editor-formats"><TextFormats field={()=>editor}/></div>
      <button class="done material" use:glass aria-label={tr("完成文字编辑")} onpointerdown={e=>e.preventDefault()} onclick={()=>finishText()}><Icon name="check"/></button>
    </div>
  {/if}
  {#if policyCopy}
    <header class="policy-header" bind:this={policyHeader}>
      <nav>
        <a class="policy-home" href="/write/" lang="en">{appName}</a>
        {#if policy?.path===privacyPath}
          <a href={language==='en'?privacyPath:privacyPath+'.'+language+'.html'}>{privacy[language].readOriginal}</a>
        {/if}
        {#each policies.filter(link=>link.path!==policy?.path) as link}
          <a href={link.path}>{link.copy[language].title}</a>
        {/each}
      </nav>
      <p>{policyNotice[language]}</p>
    </header>
    <article class="sr">
      <h1>{policyCopy.title}</h1>
      {#each policyCopy.sections as [heading,body]}
        <h2>{heading}</h2>
        <p>{body}</p>
      {/each}
    </article>
  {:else if !demo}
    <button type="button" class="return-home material" use:glass aria-label={tr('返回主页')} title={tr('返回主页')}
      disabled={!!busy || switching || !!placement || (!loaded && !log)} onclick={()=>switchTo('home')}><Icon name="home"/></button>
    <div class="board-controls" class:named={!log && !!titles[board]} title={log?undefined:titles[board]} use:mountBoards></div>
    {#if recording && !log && !temporary}
      <div class="frame-readout">{tr('浏览器')} {browserFps ?? '—'} · {tr('平移缩放')} {navigationFps ?? '—'} FPS{#if writingFps!==undefined} · {tr('书写')} {writingFps} FPS{/if}</div>
    {/if}
    {#if !log}<div class="account-save-status" role="status">{status}{google ? ' · '+(status===tr('已存本机')?cloudStatus:enabled?tr('等待同步'):tr('同步已关闭')) : ''}</div>{/if}
  {/if}
  {#if log}
    <button class="journal-settings material" use:glass disabled={!loaded} aria-label={tr("设置")} title={tr("设置")} onclick={()=>switchTo('settings')}><Icon name="settings"/></button>
    <span class="journal-role" role="status">{!loaded || status!==tr("已同步")?status:readonly?tr("共享日志 · 只读"):tr("共享日志 · 管理员可编辑")}</span>
    <button class="journal-history material" use:glass bind:this={assistButton} disabled={!loaded} aria-label={tr("助教历史对话")}
      title={tr("助教历史对话")} onclick={openFromToolbar}><Icon name="history"/></button>
  {/if}
  {#if !readonly}
  <aside aria-label={tr("绘图工具")}>
    <div class="tools material" class:personal={!log} use:glass>
      <span aria-hidden="true" class="selection material" style:--slot={activeSlot} use:glass={activeSlot*48}></span>
      {#each tools as item}
        <button class="tool" class:chosen={!selecting && !lasso && tool===item.id && !filesOpen} aria-pressed={!selecting && !lasso && tool===item.id} aria-expanded={panel && tool===item.id} aria-controls="tool-options" aria-label={item.name} onclick={()=>select(item.id)}><Icon name={item.id}/></button>
      {/each}
      {#if !temporary}
        <button class="tool" class:chosen={filesOpen} bind:this={docsButton} disabled={!loaded} aria-label={tr("文档")} aria-haspopup="menu" aria-expanded={filesOpen} aria-controls="file-panel" onclick={toggleFiles}><Icon name="file"/></button>
      {/if}
      {#if !log}
        <button class="tool" bind:this={selectButton} class:chosen={selecting && !filesOpen} disabled={!loaded} aria-label={tr("选择对象")} title={tr("选择对象（V）")} aria-pressed={selecting} onclick={chooseSelection}><Icon name="select"/></button>
        {#if !temporary}
          <button class="tool" class:chosen={lasso && !filesOpen} aria-pressed={lasso} disabled={!loaded}
            aria-label={tr('套索')} title={tr('套索（L）')} onclick={chooseLasso}><Icon name="lasso"/></button>
          <button class="tool" disabled={!loaded || !!busy} title={tr('录音')} aria-label={tr('录音')} aria-pressed={voiceActive}
            onclick={()=>{closePanels();finishText();clearSelection();voicePanel?.toggle();}}>
            <svg width="24" height="24" viewBox="0 0 24 24" fill="none" stroke={voiceActive?'#dc4238':'currentColor'} stroke-width="1.8" stroke-linecap="round" aria-hidden="true">
              <rect x="8.5" y="2" width="7" height="13" rx="3.5" fill={voiceActive?'#dc4238':'none'}/>
              <path d="M5 11a7 7 0 0 0 14 0M12 18v4m-3 0h6"/>
            </svg>
          </button>
          <button class="tool" bind:this={assistButton} disabled={!loaded} aria-label={tr("搜索 · 询问画布助教")} title={tr("搜索 · 询问画布助教")} onclick={openFromToolbar}><Icon name="search"/></button>
          <button class="tool" disabled={!loaded} aria-label={tr("设置")} title={tr("设置")} onclick={()=>switchTo('settings')}><Icon name="settings"/></button>
        {/if}
      {/if}
    </div>
    {#if panel}
      <div class="palette material" use:glass id="tool-options" role="group" aria-label={tr("{0}设置",tools.find(t=>t.id===tool)!.name)} style:--slot={tools.findIndex(t=>t.id===tool)}>
        {#if tool!=='text'}
          {@const diameter=2*nib(uprightTip,{tool,size:sizes[tool],angle:0}).a*camera.zoom}
          <div class="nib-sample" data-tool={tool} aria-hidden="true" style:--diameter={diameter+'px'} style:color={tool==='eraser'?undefined:colors[tool]}><i></i></div>
        {/if}
        <GlassSlider label={tr(tool==='text'?"{0}字号":"{0}粗细",tools.find(t=>t.id===tool)!.name)} min={ranges[tool][0]} max={ranges[tool][1]}
          step={tool==='pencil'?0.2:1} bind:value={sizes[tool]} onchange={remember} oncommit={finishSettings}/>
        {#if tool!=='eraser'}
          <div class="swatches">
            {#each palette as [label,c]}
              <button aria-label={tr("{0}色",label)} aria-pressed={colors[tool]===c} style:--swatch={c} onclick={()=>{chooseColor(c);finishSettings();}}><i></i></button>
            {/each}
            <label class="custom-color"><Icon name="palette"/><input type="color" aria-label={tr("自选颜色")} value={colors[tool]} oninput={e=>chooseColor(e.currentTarget.value)} onchange={e=>{chooseColor(e.currentTarget.value);finishSettings();}}/></label>
          </div>
        {/if}
        {#if tool==='pencil'}<div class="finger-writing" use:mountFingerWriting={fingerWriting}></div>{/if}
        {#if tool==='marker'}<div class="angle"><Icon name="angle"/><GlassSlider label={tr("荧光笔角度")} min={0} max={180} bind:value={angle} onchange={remember} oncommit={finishSettings}/></div>{/if}
      </div>
    {/if}
  </aside>
  {#if !temporary}
    <FilePanel layout={setPdfMode} open={filesOpen} docs={documents} busy={!!busy} bind:selected={selectedPdf} trigger={docsButton} close={()=>filesOpen=false}
      visit={d=>goToPage(d,0,true)} choose={()=>attachment.click()} save={saveDocument} saveBoard={exportFile}/>
    <div class="clipboard-target" bind:this={clipboardTarget} contenteditable="true" tabindex="-1"
      role="textbox" aria-label={tr("画布文件剪贴板")} inputmode="none" onbeforeinput={e=>e.preventDefault()}></div>
    <input class="file" type="file" bind:this={attachment} aria-label={tr("导入本机文件")} accept={documentAccept+',.mileswrite,.json'} onchange={attach}/>
  {/if}
  <div class="edits material" use:glass role="group" aria-label={tr("编辑历史")}>
    <button aria-label={tr("撤销")} disabled={!historyCount} onclick={undo}><Icon name="undo"/></button>
    <button aria-label={tr("重做")} disabled={!redoCount} onclick={redo}><Icon name="redo"/></button>
  </div>
  {/if}
  {#if !log}<span class="sr" role="status">{selected?blockLabel(selected):''}</span>{/if}
  <span class="saved sr">{status}</span><span class="sr" role="status">{busy || note || (status.endsWith(tr(" · 请导出")) ? status : '')}</span>
  {#if busy!==tr("正在选择画板") && (busy || note || status.endsWith(tr(" · 请导出")))}<div class="notice material" use:glass aria-hidden="true">{busy || note || status}</div>{/if}
  {#if placement}
    <DocumentPlacement doc={placement.doc} {camera} cancel={cancelPlacement} confirm={placeDocument}
      pan={(x,y)=>{engine.camera={...camera,x:camera.x+x,y:camera.y+y};engine.changed();}}/>
  {/if}
  {#if cue}<AssistantCue {cue}/>{/if}

</svelte:element>

<style>
  .return-home{position:absolute;z-index:2;top:max(14px,env(safe-area-inset-top));left:max(14px,env(safe-area-inset-left));width:44px;height:44px;border-radius:50%;display:grid;place-items:center;background:var(--control-bg,#ffffffda);color:var(--control-text,#234363)}
  .return-home + .board-controls{left:calc(max(14px,env(safe-area-inset-left)) + 52px)}
  .search-mark{position:absolute;pointer-events:none;z-index:2;border:2px solid #d68100;border-radius:7px;background:#ffcc3938}
  @media(prefers-reduced-motion:no-preference){.search-mark{animation:highlight 2.8s ease-out both}@keyframes highlight{0%,10%{opacity:0}24%,73%{opacity:1}100%{opacity:0}}}
  .transcript{width:min(440px,94%);background:var(--write-panel,#fff);color:inherit;padding:22px;border:1px solid #838d9a55;border-radius:22px;box-shadow:0 14px 72px #1f2d4440;margin:auto}
  .transcript::backdrop{background:#17243642}
  .transcript h2{margin:0 0 14px;font-size:18px}
  .transcript textarea{font:inherit;font-size:17px;color:inherit;width:100%;height:140px;resize:vertical;background:#8b9dc412;border-radius:12px;padding:12px;border:1px solid #8190a480}
  .transcript div{display:flex;justify-content:flex-end;flex-wrap:wrap;gap:8px;margin-top:12px}
  .transcript button{font:inherit;color:inherit;border-radius:20px;padding:0 12px;height:44px;background:#8190a420}
  .transcript button:last-child{background:#155fc5;color:#fff}
</style>
