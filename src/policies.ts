import type { Language } from './language';

type PolicyCopy = {
  title: string;
  sections: readonly (readonly [heading: string, body: string])[];
};

export type Policy = { path: string; copy: Record<Language, PolicyCopy> };

export const policyNotice = {
  'zh-Hans': '可在画板上编辑或做批注。改动仅自己可见，刷新或离开后即丢弃。',
  'zh-Hant': '可在畫板上編輯或做批註。改動僅自己可見，重新整理或離開後即捨棄。',
  en: 'Edit or annotate the board. Changes are visible only to you and are discarded when you reload or leave.',
};

export const policies = [
  {
    path: '/write/Privacy',
    copy: {
      'zh-Hans': {
        title: '隐私权政策',
        sections: [
          ['Google 登录', 'Miles Write 使用 Google 帐号标识来识别你的帐号、隔离画板并建立登录会话。登录只请求 OpenID 权限。会话 Cookie 用于维持登录。'],
          ['画板与 Google Drive', '个人画板、导入的文件和助教对话可保存在当前浏览器。你主动开启同步并授权后，浏览器会在你的 Google Drive 私有应用数据文件夹中读写 Miles Write 画板、笔迹和附件。该权限仅限本应用的文件夹。服务端加密保存刷新令牌，用于换取访问令牌。'],
          ['画布助教与自动命名', '使用助教时，所发送的问题、可见画面及选用的附件预览会交给助教和模型服务处理。为画板或文件自动命名时，有限的文字和页面预览也会交给模型服务生成标题。'],
          ['管理授权和数据', '你可以在「画板与账户」关闭 Drive 同步，也可以在 Google 帐号的第三方连接设置中撤销授权。已经同步的文件可在 Google Drive 的应用管理中删除。可以先导出需要的画板，再清除浏览器站点数据。'],
          ['公开画板', '本政策和服务条款可公开阅读。你在这两张画板上的编辑与批注仅留在当前页面内存中，刷新或离开即丢弃。'],
        ],
      },
      'zh-Hant': {
        title: '隱私權政策',
        sections: [
          ['Google 登入', 'Miles Write 使用 Google 帳戶識別碼來辨識你的帳戶、隔離畫板並建立登入工作階段。登入只要求 OpenID 權限。工作階段 Cookie 用於維持登入。'],
          ['畫板與 Google Drive', '個人畫板、匯入的檔案和助教對話可儲存在目前的瀏覽器。你主動啟用同步並授權後，瀏覽器會在你的 Google Drive 私人應用程式資料資料夾中讀寫 Miles Write 畫板、筆跡和附件。權限僅限本應用程式的資料夾。伺服器加密儲存更新權杖，用來換取存取權杖。'],
          ['畫布助教與自動命名', '使用助教時，送出的問題、可見畫面與所選附件預覽會交由助教和模型服務處理。為畫板或檔案自動命名時，有限的文字和頁面預覽也會交由模型服務產生標題。'],
          ['管理授權和資料', '你可以在「畫板與帳戶」關閉 Drive 同步，也可以在 Google 帳戶的第三方連結設定中撤銷授權。已同步的檔案可在 Google Drive 的應用程式管理中刪除。你可以先匯出需要的畫板，再清除瀏覽器的網站資料。'],
          ['公開畫板', '本政策和服務條款可公開閱讀。你在這兩張畫板上的編輯與批註只留在目前頁面的記憶體中，重新整理或離開即捨棄。'],
        ],
      },
      en: {
        title: 'Privacy Policy',
        sections: [
          ['Google sign-in', 'Miles Write uses your Google account identifier to recognize your account, keep boards separate and create a sign-in session. Sign-in requests only the OpenID scope. A session cookie keeps you signed in.'],
          ['Boards and Google Drive', 'Personal boards, imported files and tutor conversations can be stored in your browser. If you enable and authorize sync, your browser reads and writes Miles Write boards, ink and attachments in its private app data folder in your Google Drive. The permission is limited to that folder. The server stores an encrypted refresh token to obtain access tokens.'],
          ['Canvas tutor and automatic naming', 'When you use the tutor, the submitted question, visible canvas and selected attachment previews are processed by the tutor and model services. Automatic naming sends limited text and page previews to a model service to generate titles for boards or files.'],
          ['Manage access and data', 'You can turn Drive sync off in Boards and account or revoke access in your Google Account’s third-party connections settings. You can delete synced files through Google Drive’s app settings. Export any boards you want to keep before clearing browser site data.'],
          ['Public boards', 'This policy and the Terms of Service are publicly available. Your edits and annotations on those boards stay in the current page’s memory and are discarded when you reload or leave.'],
        ],
      },
    },
  },
  {
    path: '/write/Privacy/public',
    copy: {
      'zh-Hans': {
        title: '服务条款',
        sections: [
          ['使用 Miles Write', 'Miles Write 提供手写、绘图、文档批注与画布助教。个人画板使用你的 Google 帐号登录。Drive 同步是可选功能，启用前需要另行授权。'],
          ['你的内容', '你保留对自己内容的权利。请只上传或分享你有权使用的材料，并在启用同步或向助教发送内容时遵守相关的保密和个人信息要求。'],
          ['合理使用', '请遵守适用法律，尊重他人的权利。请勿使用 Miles Write 传播恶意内容、未经授权访问他人的帐号或数据，或干扰服务运行。'],
          ['保存和第三方服务', '清除浏览器站点数据可能移除本机画板。请导出需要保留的内容。Google 登录与 Drive 同步依赖 Google 服务，使用时也适用 Google 的相关条款。'],
          ['助教和公开画板', '助教生成的答案可能出错，请自行核对。隐私权政策和服务条款的公开画板可以临时批注，批注只对自己可见。页面发布的原文为准。'],
        ],
      },
      'zh-Hant': {
        title: '服務條款',
        sections: [
          ['使用 Miles Write', 'Miles Write 提供手寫、繪圖、文件批註與畫布助教。個人畫板使用你的 Google 帳戶登入。Drive 同步是選用功能，啟用前需要另外授權。'],
          ['你的內容', '你保有自己內容的權利。請僅上傳或分享你有權使用的材料，並在啟用同步或向助教傳送內容時遵守相關的保密和個人資料要求。'],
          ['合理使用', '請遵守適用法律並尊重他人的權利。請勿使用 Miles Write 散布惡意內容、未經授權存取他人的帳戶或資料，或干擾服務運作。'],
          ['儲存和第三方服務', '清除瀏覽器網站資料可能移除本機畫板。請匯出需要保留的內容。Google 登入與 Drive 同步仰賴 Google 服務，使用時也適用 Google 的相關條款。'],
          ['助教和公開畫板', '助教產生的答案可能有誤，請自行核對。隱私權政策和服務條款的公開畫板可以暫時批註，批註只對自己可見。以頁面發布的原文為準。'],
        ],
      },
      en: {
        title: 'Terms of Service',
        sections: [
          ['Using Miles Write', 'Miles Write provides handwriting, drawing, document annotation and a canvas tutor. Personal boards use Google sign-in. Drive sync is optional and requires separate authorization.'],
          ['Your content', 'You retain rights to your own content. Upload or share only material you have permission to use. Follow applicable confidentiality and privacy requirements when you sync or send content to the tutor.'],
          ['Acceptable use', 'Follow applicable laws and respect other people’s rights. Do not use Miles Write to distribute malicious content, access accounts or data without permission, or disrupt the service.'],
          ['Saving and third-party services', 'Clearing browser site data can remove local boards. Export the content you want to keep. Google sign-in and Drive sync depend on Google services and are also subject to Google’s terms.'],
          ['The tutor and public boards', 'Tutor answers may contain errors. Check the results before relying on them. You can annotate the public Privacy Policy and Terms of Service boards privately. The published text is authoritative.'],
        ],
      },
    },
  },
] as const satisfies readonly Policy[];

export function policyAt(pathname: string): Policy | undefined {
  return policies.find(policy => policy.path === pathname.replace(/\/$/, '').replace(/\.html$/, ''));
}
