import type {Box,Camera} from './ink';
import type {Anchor} from './ai-gesture';

export type BoardChat={id:string;x:number;y:number;scale:number;width:number;height:number};
type Size={width:number;height:number};
// Keep a newly framed chat clear of the board selector and account controls.
const topInset=64,edge=14;

const key=(board:number)=>'miles-write-board-chat-'+board;
const validId=(id:unknown):id is string=>typeof id==='string' && /^[a-f0-9-]{36}$/i.test(id);
const validPose=(p:Partial<BoardChat>)=>Number.isFinite(p.x) && Number.isFinite(p.y) &&
  typeof p.scale==='number' && p.scale>0 && p.scale<=64;

export function placeChat(camera:Camera,anchor:Anchor,view:Size):BoardChat{
  const width=Math.max(1,Math.min(448,view.width-28)),height=Math.max(1,Math.min(500,view.height-topInset-edge));
  const left=anchor.x+width+30<=view.width?anchor.x+18:anchor.x-width-18;
  const x=Math.max(12,Math.min(view.width-width-12,left));
  const y=Math.max(topInset,Math.min(view.height-height-edge,anchor.y-height*.4));
  return {id:crypto.randomUUID(),x:camera.x+x/camera.zoom,y:camera.y+y/camera.zoom,
    width,height,scale:1/camera.zoom};
}

export function saveChat(board:number,chat:BoardChat|null){
  if(board<=0)return;
  try{
    if(chat)localStorage.setItem(key(board),JSON.stringify(chat));
    else localStorage.removeItem(key(board));
    localStorage.removeItem('miles-write-open-chat-'+board);
    localStorage.removeItem('miles-write-assistant-frame-'+board);
  }catch{/* Storage-disabled sessions keep their board object in memory. */}
}

export function readChat(board:number,camera:Camera,anchor:Anchor,view:Size):BoardChat|undefined{
  try{
    const data=JSON.parse(localStorage.getItem(key(board))??'null');
    if(data && validId(data.id) && validPose(data) && Number.isFinite(data.width) && data.width>0 && data.width<=448 &&
      Number.isFinite(data.height) && data.height>0 && data.height<=500)return data;
    const id=localStorage.getItem('miles-write-open-chat-'+board);
    if(!validId(id))return;
    const chat=placeChat(camera,anchor,view);chat.id=id;
    const pose=JSON.parse(localStorage.getItem('miles-write-assistant-frame-'+board)??'null');
    if(pose && validPose(pose)){chat.x=pose.x;chat.y=pose.y;chat.scale=pose.scale;}
    saveChat(board,chat);return chat;
  }catch{return;}
}

export function chatBounds(chat:BoardChat):Box{
  return {x:chat.x,y:chat.y,right:chat.x+chat.width*chat.scale,bottom:chat.y+chat.height*chat.scale};
}

// Find the object by moving the viewport, preserving its position beside other board content.
export function cameraForChat(chat:BoardChat,camera:Camera,view:Size):Camera{
  const w=chat.width*chat.scale,h=chat.height*chat.scale;
  const left=(chat.x-camera.x)*camera.zoom,top=(chat.y-camera.y)*camera.zoom;
  if(left>=0 && top>=topInset && left+w*camera.zoom<=view.width && top+h*camera.zoom<=view.height)return camera;
  const zoom=Math.max(.125,Math.min(camera.zoom,(view.width-28)/w,(view.height-topInset-edge)/h));
  return {zoom,x:chat.x+w/2-view.width/(2*zoom),y:chat.y+h/2-(view.height+topInset-edge)/(2*zoom)};
}
