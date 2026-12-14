/** Keep a portable Markdown answer alongside the interactive OpenUI program. */
export function splitAnswer(source:string){
  const open=/^`{3}openui[ \t]*\r?\n/im.exec(source);
  if(!open)return {text:source,program:''};
  const rest=source.slice(open.index+open[0].length);
  const end=/^`{3}[ \t]*\r?$/m.exec(rest);
  return {text:(source.slice(0,open.index)+(end?rest.slice(end.index+end[0].length):'')).trim(),
    program:(end?rest.slice(0,end.index):rest).trim()};
}

// Auto-placement is an opt-in shortcut for unambiguous commands. The model's
// flag alone never grants permission; everything else keeps the Add button.
export function requestedPlacement(question:string){
  const value=question.trim().toLowerCase().replace(/[.!。！]+$/u,'').trim();
  if(!value || /[?？"“”「」『』\n]|不|别|別|勿|禁止|如果|假如|假设|假設|是否|怎么|怎麼|如何|能否|可以吗|可以嗎|只要|仅|僅|例如|例子|示例|翻译|翻譯|\b(?:not|never|no|if|without|avoid|only|example|explain|translate|unless)\b|n['’]t/u.test(value))return false;
  const compact=value.replace(/\s/g,'');
  return /^(?:请|請)?(?:把.{1,64}|将.{1,64}|將.{1,64}|.{1,100}(?:并|並|然后|然後))?(?:加入|添加到|加到|放到|放入|写到|寫到|写入|寫入|插入|插到)(?:当前|當前|我的)?(?:画板|畫板|画布|畫布|首屏)上?$/u.test(compact) ||
    /^(?:please )?(?:add|insert|put|write|place) (?:[\w -]{1,64} )?(?:on|to|onto|into) (?:the |this |my )?(?:canvas|board)$/u.test(value);
}

// Stored with the editable text, never interpreted during import or paint.
export function storedExercise(program:string){
  if(!program || program.length>=16000 || !/^root\s*=/m.test(program))return;
  const data=new TextEncoder().encode(program);
  if(data.length>=16000)return;
  return btoa(String.fromCharCode(...data));
}

export function exerciseSource(value:unknown){
  if(typeof value!=='string' || !value || value.length>21332 || value.length%4)return;
  try{
    const raw=atob(value);
    if(!raw || raw.length>=16000 || btoa(raw)!==value)return;
    const program=new TextDecoder('utf-8',{fatal:true}).decode(Uint8Array.from(raw,c=>c.charCodeAt(0)));
    if(program.trim())return program;
  }catch{ /* Invalid or incomplete portable input. */ }
}
