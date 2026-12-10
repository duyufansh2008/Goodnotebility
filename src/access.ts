export type Role='user'|'admin'|'offline';
type Session={role:'user'|'admin'|null;expires?:number;proof?:string};
const receiptKey='miles-write-personal-receipt';

export async function api<T>(path:string,method='GET',data?:unknown):Promise<T>{
  const res=await fetch('./api/'+path,{method,cache:'no-store',credentials:'same-origin',
    ...(data===undefined?{}:{headers:{'Content-Type':'application/json'},body:JSON.stringify(data)})});
  const value=await res.json();
  if(!res.ok)throw Object.assign(Error(value.error || '请求失败'),{status:res.status});
  return value as T;
}
function remember(s:Session){
  try{
    if(s.role)localStorage.setItem(receiptKey,JSON.stringify({expires:s.expires,proof:s.proof}));
    else localStorage.removeItem(receiptKey);
  }catch{}
  return s.role;
}
export async function authenticate(code:string){return remember(await api<Session>('session','POST',{code}));}
export async function signOut(){
  await api('session','DELETE');remember({role:null});
}
export async function currentRole():Promise<Role|null>{
  try{return remember(await api<Session>('session'));}
  catch(err){
    // A failed network connection can grant only previously authorized local editing.
    if(!(err instanceof TypeError))return null;
    try{
      const {expires,proof}=JSON.parse(localStorage.getItem(receiptKey) || '{}');
      if(!Number.isSafeInteger(expires) || expires<=Date.now() || typeof proof!=='string')return null;
      const key=await crypto.subtle.importKey('jwk',await (await fetch('./offline-key.json')).json(),'Ed25519',false,['verify']);
      if(await crypto.subtle.verify('Ed25519',key,Uint8Array.from(atob(proof),c=>c.charCodeAt(0)),new TextEncoder().encode('personal:'+expires)))return 'offline';
    }catch{}
    return null;
  }
}
