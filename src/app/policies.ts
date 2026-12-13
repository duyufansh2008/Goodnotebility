import type { Language } from '../../shared/language.ts';
import { privacy, privacyBoardPath, privacyPath, type PolicyCopy } from './privacy-copy.ts';

export type Policy = { path: string; copy: Record<Language, PolicyCopy> };

export const policyNotice = {
  'zh-Hans': '可在画板上编辑或做批注。改动仅自己可见，刷新或离开后即丢弃。',
  'zh-Hant': '可在畫板上編輯或做批註。改動僅自己可見，重新整理或離開後即捨棄。',
  en: 'Edit or annotate the board. Changes are visible only to you and are discarded when you reload or leave.',
};

export const policies = [
  {path:privacyPath,copy:privacy},
  {
    path: '/write/Privacy/public',
    copy: {
      'zh-Hans': {
        title: '服务条款',
        sections: [
          ['使用 Goodnotebility', 'Goodnotebility 提供手写、绘图、文档批注与画布助教。个人画板使用你的 Google 帐号登录。登录时会请求 Drive 同步权限。授权后默认开启，可在设置中关闭。'],
          ['你的内容', '你保留对自己内容的权利。请只上传或分享你有权使用的材料，并在启用同步或向助教发送内容时遵守相关的保密和个人信息要求。'],
          ['合理使用', '请遵守适用法律，尊重他人的权利。请勿使用 Goodnotebility 传播恶意内容、未经授权访问他人的帐号或数据，或干扰服务运行。禁止使用助教或 Google API 制作、编辑、索取或传播未经当事人同意的私密图像（NCII）。'],
          ['保存和第三方服务', '清除浏览器站点数据可能移除本机画板。请导出需要保留的内容。Google 登录与 Drive 同步依赖 Google 服务，使用时也适用 Google 的相关条款。'],
          ['助教和公开画板', '助教生成的答案可能出错，请自行核对。隐私权政策和服务条款的公开画板可以临时批注，批注只对自己可见。页面发布的原文为准。'],
        ],
      },
      'zh-Hant': {
        title: '服務條款',
        sections: [
          ['使用 Goodnotebility', 'Goodnotebility 提供手寫、繪圖、文件批註與畫布助教。個人畫板使用你的 Google 帳戶登入。登入時會要求 Drive 同步權限。授權後預設啟用，可在設定中關閉。'],
          ['你的內容', '你保有自己內容的權利。請僅上傳或分享你有權使用的材料，並在啟用同步或向助教傳送內容時遵守相關的保密和個人資料要求。'],
          ['合理使用', '請遵守適用法律並尊重他人的權利。請勿使用 Goodnotebility 散布惡意內容、未經授權存取他人的帳戶或資料，或干擾服務運作。禁止使用助教或 Google API 製作、編輯、索取或散布未經當事人同意的私密影像（NCII）。'],
          ['儲存和第三方服務', '清除瀏覽器網站資料可能移除本機畫板。請匯出需要保留的內容。Google 登入與 Drive 同步仰賴 Google 服務，使用時也適用 Google 的相關條款。'],
          ['助教和公開畫板', '助教產生的答案可能有誤，請自行核對。隱私權政策和服務條款的公開畫板可以暫時批註，批註只對自己可見。以頁面發布的原文為準。'],
        ],
      },
      en: {
        title: 'Terms of Service',
        sections: [
          ['Using Goodnotebility', 'Goodnotebility provides handwriting, drawing, document annotation and a canvas tutor. Personal boards use Google sign-in. Sign-in asks for Drive sync permission. Sync starts by default if you grant access, and you can turn it off in Settings.'],
          ['Your content', 'You retain rights to your own content. Upload or share only material you have permission to use. Follow applicable confidentiality and privacy requirements when you sync or send content to the tutor.'],
          ['Acceptable use', 'Follow applicable laws and respect other people’s rights. Do not use Goodnotebility to distribute malicious content, access accounts or data without permission, or disrupt the service. Using the tutor or Google APIs to create, edit, request or distribute non-consensual intimate imagery (NCII) is prohibited.'],
          ['Saving and third-party services', 'Clearing browser site data can remove local boards. Export the content you want to keep. Google sign-in and Drive sync depend on Google services and are also subject to Google’s terms.'],
          ['The tutor and public boards', 'Tutor answers may contain errors. Check the results before relying on them. You can annotate the public Privacy Policy and Terms of Service boards privately. The published text is authoritative.'],
        ],
      },
    },
  },
] as const satisfies readonly Policy[];

export function policyAt(pathname: string): Policy | undefined {
  const path=pathname===privacyBoardPath?privacyPath:pathname.replace(/\/$/, '').replace(/\.html$/, '');
  return policies.find(policy => policy.path === path);
}
