import { layoutText, type TextItem } from './text';

export const releasePrefix='000000000000000-release-';
const releases=[
  [
    "colors-and-type",
    "彩墨、打字与可编辑的更新记录",
    "点开工具即可调整粗细。铅笔和荧光笔各自记住颜色。鼠标可以书写、整形和擦除。选择文字工具，在纸上点一下即可打字，再点已有文字可以编辑。更新记录也成为一张可以涂写、修改和擦除的独立画布。"
  ],
  [
    "held-shapes",
    "停笔整形与玻璃工具栏",
    "用铅笔或荧光笔画线或绕一圈，在末端停约半秒，可将接近目标的笔迹整理成直线、圆、正方形或长方形。继续拖动可调整，抬笔确认。双指围绕指间中心缩放，笔杆投影优先采用最新姿态。工具栏改用 Liquid Glass 玻璃图标。"
  ],
  [
    "steady-pencil",
    "慢写铅笔防抖",
    "慢写横画时，铅笔会轻轻抚平线条上的细小起伏。快写和急转角直接跟随原始采样。落笔即显示，收笔停在笔尖抬起的位置。新笔迹在缩放和重开后沿用落笔时的防抖尺度，旧笔记沿用原来的笔形。"
  ],
  [
    "turns",
    "连续书写与转折",
    "连写短笔时只重绘笔迹覆盖的区域。直线可预览约一帧的笔尖轨迹，转折时缩短预测，停笔后自动收回。笔宽和侧锋使用最近一次实测的压力与倾角。"
  ],
  [
    "resolution",
    "高清笔迹与单指平移",
    "笔杆投影随最新姿态更新。高清画布会根据绘制负载自动调节分辨率，在支持的显示器和浏览器上以最高 120 Hz 为目标。单指拖动画布，双指缩放，只有触控笔能书写或擦除。落笔时会暂停手势，并过滤大面积触点。"
  ],
  [
    "hover",
    "笔杆投影与连续落笔",
    "悬停与落笔时会显示沿笔身方向的柔和投影。快速点写时，每次落笔独立记录；在 iPad 上补接遗漏的结束事件和触控笔采样。旧版可从载入最新版画布更新，保留已有笔记。"
  ],
  [
    "opening",
    "首次开放手写测试",
    "现在打开即进入无限画布。右侧可选择黑色铅笔、橡皮或黄色荧光笔，分别调节粗细。支持压感、侧锋、悬停预览、双指平移缩放、撤销和重做。\n笔迹保存在本机，首次完成离线缓存后可断网重开。画布选项支持导出和导入备份。"
  ],
  [
    "local-files",
    "在原 PDF 上批注",
    "右侧文件按钮可以从本机打开照片、PDF、Word 和纯文本，在页面上直接书写。导出批注 PDF 会保留原文及各页上的笔迹和文字。整个画布也能分页导出 PDF 或 Word，包含页外笔记。文件处理在浏览器内完成。"
  ],
  [
    "paste-pdf",
    "直接粘贴 PDF",
    "复制 PDF 文件后，在画布按 ⌘V 或 Ctrl+V。触屏可在右侧「文件与导出」中选择「粘贴 PDF」。所有页面都在本机打开，可以继续书写和导出批注。"
  ],
  [
    "document-navigation",
    "在文件与页码之间跳转",
    "右侧「文档」列出当前画布的全部文件，点文件名即可将首页或照片移到屏幕中央。PDF 出现在屏幕内时，拖动右下角页码可以翻页。撤销和重做已移至左下角，双指仍可缩放画布。笔触粗细、文档与更多菜单采用 Liquid Glass 控件。"
  ]
] as const;

export function releaseNotes():TextItem[] {
  const notes:TextItem[]=[];
  let y=40;
  function block(id:string,text:string,size:number,color='#252831'){
    const item:TextItem={tool:'text',id:releasePrefix+id,x:40,y,width:544,text,size,color};
    notes.push(item);y=layoutText(item).box.bottom+8;
  }
  block('title','画布更新记录',32);
  block('date','2026 年 12 月 10 日',15,'#506580');
  for(const [id,title,body] of releases){
    y+=16;block(id+'-title',title,23);block(id+'-body',body,17);
  }
  return notes;
}
