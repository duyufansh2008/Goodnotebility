// Keep model distribution on the same origin as the opt-in handwriting models.
// No audio or text is needed on the server.
import {execFileSync} from 'node:child_process';
import {createHash} from 'node:crypto';
import {mkdirSync,existsSync,readFileSync,renameSync,copyFileSync} from 'node:fs';
import {model,revision,weights} from '../src/voice/model.ts';

const dir='public/'+model+'/';
const upstream='https://huggingface.co/lorneluo/sherpa-onnx-x-asr-480ms-streaming-zipformer-transducer-zh-en-punct-int8-2026-06-05/resolve/'+revision+'/';
const cache=process.env.WRITE_VOICE_CACHE;
mkdirSync(dir,{recursive:true});
if(cache)mkdirSync(cache,{recursive:true});
const started=Date.now();
let hits=0,downloaded=0;
for(const [name,size,hash] of weights){
  const path=dir+name;
  function verified(file){
    if(!existsSync(file))return false;
    const data=readFileSync(file);
    return data.length===size && createHash('sha256').update(data).digest('hex')===hash;
  }
  if(verified(path)){hits++;continue;}
  const source=cache ? cache+'/'+name : path;
  if(cache && verified(source)){copyFileSync(source,path);hits++;continue;}
  const tmp=source+'.'+process.pid;
  execFileSync('curl',['-fsSL','--proto','=https','--retry','2','--max-time','300',upstream+name,'-o',tmp]);
  if(!verified(tmp))throw Error('X-ASR model digest mismatch: '+name);
  renameSync(tmp,source);
  downloaded+=size;
  if(cache)copyFileSync(source,path);
}
if(process.env.GITHUB_ACTIONS)console.log('语音资源准备', {hits,downloadedBytes:downloaded,ms:Date.now()-started});
copyFileSync('node_modules/@sherpaw/asr/LICENSE',dir+'LICENSE.txt');
