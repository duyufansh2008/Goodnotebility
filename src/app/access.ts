import {tr} from '../locales/i18n';
import {homePath} from '../../shared/routes';
export type Role='user'|'admin'|'offline';
export type AccountRole=Exclude<Role,'offline'>;
export type Session={role:Role|null;subject?:string;expires?:number;proof?:string;drive?:boolean;notability?:boolean};
export const receiptKey='miles-write-google-session';
let subject='';
export const activeSubject=()=>subject;
export const scoped=(key:string)=>key+':'+subject;
export async function api<T>(path:string,method='GET',data?:unknown):Promise<T>{
  const res=await fetch('./api/'+path,{method,cache:'no-store',credentials:'same-origin',
    headers:{...(subject && {'X-Write-Subject':subject}),...(data!==undefined && {'Content-Type':'application/json'})},
    ...(data!==undefined && {body:JSON.stringify(data)})});
  const value=await res.json();
  if(!res.ok)throw Object.assign(Error(tr(value.error || '请求失败')),{status:res.status});
  return value as T;
}
function remember(s:Session){
  if(subject && s.subject && subject!==s.subject){location.reload();throw Error('正在切换账户');}
  subject=s.subject || '';
  try{if(s.role)localStorage.setItem(receiptKey,JSON.stringify(s));else localStorage.removeItem(receiptKey);}catch{}
  return s;
}
export async function authenticate(username:string,password:string):Promise<AccountRole>{
  const s=remember(await api<Session>('admin-session','POST',{username,password}));
  if(s.subject!=='admin' || !s.role || s.role==='offline')throw Error(tr('登录失败，请重试'));
  return s.role;
}
export async function googleLogin(mode:'login'|'drive'|'notability'){
  const {url}=await api<{url:string}>('auth/google/start','POST',{mode,subject});
  if(new URL(url).origin!=='https://accounts.google.com')throw Error('Google 登录地址无效');
  location.assign(url);
}
export async function signOut(){await api('session','DELETE');remember({role:null});location.replace(homePath);}
export async function currentSession():Promise<Session>{
  try{return remember(await api<Session>('session'));}
  catch(err){
    if(!(err instanceof TypeError))return {role:null};
    try{
      const s:Session=JSON.parse(localStorage.getItem(receiptKey) || '{}');
      if(!s.subject || !s.expires || s.expires<=Date.now() || typeof s.proof!=='string')return {role:null};
      const key=await crypto.subtle.importKey('jwk',await (await fetch('./offline-key.json')).json(),'Ed25519',false,['verify']);
      if(await crypto.subtle.verify('Ed25519',key,Uint8Array.from(atob(s.proof),c=>c.charCodeAt(0)),new TextEncoder().encode('google-personal:'+s.subject+':'+s.expires))){
        subject=s.subject;return {...s,role:'offline'};
      }
    }catch{}
    return {role:null};
  }
}
