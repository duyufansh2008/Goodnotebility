// The browser only contacts /write/. Verify upstream files before publishing them.
import {createHash} from 'node:crypto';
import {execFileSync} from 'node:child_process';
import {mkdirSync,readFileSync,writeFileSync,existsSync,renameSync} from 'node:fs';
import {parse} from 'yaml';

const dir='public/search-v1/',cache=process.env.WRITE_MODEL_CACHE || 'node_modules/.cache/write-ocr/';
mkdirSync(dir,{recursive:true});
mkdirSync(cache,{recursive:true});
const manifest={};
const started=Date.now();
let hits=0,downloaded=0;
const hash=data=>createHash('sha256').update(data).digest('hex');
function save(name,data){
  writeFileSync(dir+name,data);
  manifest[name]={size:Buffer.byteLength(data),hash:hash(data)};
}
function model(file,repo,expected,revision='main'){
  const path=cache+'/'+file;
  const url='https://huggingface.co/PaddlePaddle/'+repo+'/resolve/'+revision+'/'+(file.endsWith('yml')?'inference.yml':'inference.onnx');
  if(existsSync(path)){
    const data=readFileSync(path);
    if(hash(data)===expected){hits++;return data;}
  }
  const tmp=path+'.'+process.pid;
  execFileSync('curl',['-fsSL','--proto','=https','--retry','2','--max-time','240',url,'-o',tmp]);
  const data=readFileSync(tmp);
  if(hash(data)!==expected)throw Error('Model digest changed: '+repo);
  renameSync(tmp,path);
  downloaded+=data.length;
  return data;
}
for(const [name,onnx,yml] of [
  ['small','5435fd747c9e0efe15a96d0b378d5bd157e9492ed8fd80edf08f30d02fa24634','ab078671bb49f06228eadccd34f1bb501e157f7a047095ffb943ba81512c77d1'],
  ['medium','9c09abf0957f7968c7586464b7397b84ad2387a0497a351af40e9acc71b673ba','991b700facf5b50a7de193468207d5f4255b538dde0d312ae3b7c7a9b6873129']
]){
  const repo='PP-OCRv6_'+name+'_rec_onnx';
  save(name+'.onnx',model(name+'.inference.onnx',repo,onnx));
  const dict=parse(model(name+'.inference.yml',repo,yml).toString()).PostProcess.character_dict;
  save(name+'.json',JSON.stringify(['',...dict,' ']));
}
// The native high quality mode uses a separate detector. Keep it out of the Web download manifest.
writeFileSync(dir+'medium-det.onnx',model('medium-det.onnx','PP-OCRv6_medium_det_onnx',
  'eb13b44b25bb36f89528b68720af8a61d9cf381176107f465db1757b65d086e1','61323801669c338b7891481ec7bac61ce31b576a'));
save('det.onnx',model('det.onnx','PP-OCRv5_mobile_det_onnx','a431985659dc921974177a95adcfbb90fd9e51989a5e04d70d0b75f597b6e61d'));
if(process.env.GITHUB_ACTIONS)console.log('OCR 资源准备', {hits,downloadedBytes:downloaded,ms:Date.now()-started});
for(const [name,entry,suffix] of [['gpu','ort','.jsep'],['cpu','ort.wasm','']]){
  const dist='node_modules/onnxruntime-web/dist/';
  save(name+'.js',readFileSync(dist+entry+'.bundle.min.mjs'));
  save(name+'.wasm',readFileSync(dist+'ort-wasm-simd-threaded'+suffix+'.wasm'));
}
writeFileSync(dir+'manifest.json',JSON.stringify(manifest));

// Native-only motion recognition. Keep the public license alongside its model,
// without adding these optional resources to the browser download manifest.
for (const name of ['ARPHICPL.TXT','hanzi-v1.mwt','notation-v1.mwt']) {
  writeFileSync(dir+name,readFileSync('assets/inktext/'+name));
}
