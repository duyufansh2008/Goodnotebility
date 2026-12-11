/** Keep a portable Markdown answer alongside the interactive OpenUI program. */
export function splitAnswer(source:string){
  const open=/^`{3}openui[ \t]*\r?\n/im.exec(source);
  if(!open)return {text:source,program:''};
  const rest=source.slice(open.index+open[0].length);
  const end=/^`{3}[ \t]*\r?$/m.exec(rest);
  return {text:(source.slice(0,open.index)+(end?rest.slice(end.index+end[0].length):'')).trim(),
    program:(end?rest.slice(0,end.index):rest).trim()};
}
