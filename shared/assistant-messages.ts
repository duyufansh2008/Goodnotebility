import type {MessageTable} from './language.ts';

// Response text shared by the tutor gateway and the client. Prompts stay in tutor-prompts.json.
export default {
  "数学作图":["數學作圖","Graph"],
  "预览修改":["預覽修改","Proposed change"],
  "解释这张画布":["解釋這張畫布","Explain this canvas"],
  "正在读取…":["正在讀取…","Loading…"],
  "AI 回答中断，请重试":["AI 回答中斷，請重試","The answer was interrupted. Try again."],
  "根据所附资料取名":["根據所附資料取名","Name the attached material."],
  "教学图已生成":["教學圖已產生","Your educational diagram is ready."],
  "Excel 已生成":["Excel 已生成","Your spreadsheet is ready."],
  "文字已准备好":["文字已準備好","Your text is ready."],
  "上一条回答已准备好":["上一條回答已準備好","Your previous answer is ready."],
} satisfies MessageTable;
