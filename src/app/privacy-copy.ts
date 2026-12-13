import type { Language } from '../../shared/language.ts';

export type PolicyCopy = {
  title: string;
  sections: readonly (readonly [heading: string, body: string])[];
};

export const privacyDate = '2026-12-12';

export const privacy = {
  'zh-Hans': {
    title: '隐私权政策',
    intro: '本政策适用于 Goodnotebility（miles.bar/write）。我们用 Google 账号标识让你登录。登录时同时请求 Drive 权限。经你授权后，画板默认同步到你自己的 Google Drive，你可以在设置中关闭同步。',
    operator: '由 Miles 维护',
    updated: '更新日期',
    openBoard: '在画板中打开',
    readOriginal: '阅读原文',
    contents: '政策目录',
    resources: '相关政策和数据管理',
    links: ['Google API 服务用户数据政策', 'Google 隐私权政策', '管理 Google 第三方连接', 'Google Drive 设置', 'Cloudflare 隐私政策', 'Miles 维护者主页'],
    sections: [
      ['我们访问哪些 Google 数据', '使用 Google 登录时，Goodnotebility 请求 OpenID 与电子邮件权限（openid、email）。我们用 Google 返回的稳定账号标识（sub）识别你、隔离个人画板及建立登录会话。我们只在登录时用 Google 已验证的电子邮件判断你是否有权编辑共享更新日志。用户的邮箱地址不写入会话或画板。登录不请求姓名、头像、通讯录或普通 Drive 文件。你的 Google 密码由 Google 处理。\n\nGoodnotebility 登录时同时请求 https://www.googleapis.com/auth/drive.appdata。你同意后，同步默认开启。若你只同意登录权限，仍可使用本机画板。可以在「设置」随时开启或关闭同步。此权限仅可读取和写入 Goodnotebility 在你 Google Drive 中的私有应用数据目录（appDataFolder），无法访问你在普通 Drive 中的文件或其他应用的目录。'],
      ['这些数据如何使用与储存', '我们用 Google 账号标识建立会话，并为本机资料划分账号。网站服务器保存账号标识、会话凭证的散列和到期时间。浏览器会保留签名登录凭证，用于在会话有效期内离线打开这个账号在本机的画板。\n\n你开启同步后，浏览器直接与 Google Drive 读写同步记录。内容可以包括画板名、手写笔迹、文字、批注、已导入的文件及其原始数据，以及用于合并改动的版本与对象标识。同步只用于在你的设备之间备份、合并和还原个人画板。Goodnotebility 服务器不经手这些同步文件。服务器加密保存获授权账号的 Google Drive 刷新令牌，并按需向 Google 换取短期访问令牌交给该账号的浏览器。'],
      ['本机画板、助教和自动命名', '本机搜索默认关闭。开启后浏览器下载并缓存识别模型，在设备上处理笔迹和文档。搜索词和索引不会发送到服务器或 Google Drive。关闭后可在搜索设置中清除索引。主动插入画板的识别文字按普通画板内容处理。\n\n个人画板、已导入文件、助教对话和应用设置可保存在当前浏览器的 IndexedDB 或本机存储中。助教对话记录单独存于本机。若把助教输出加入画板，该输出将成为画板内容，在开启同步时也会随画板同步。首页和公开政策画板的试写只留在当前页面内存。\n\n使用画布助教时，你提交的问题、最近几轮对话、当时可见画板的截图及所选附件的预览会经 Goodnotebility 转交给 To-Tokens（totokens.cc），用于生成答复或你要求的画板内容。长按手势启动自动讲解时，也会发送可见画面。多页附件最多发送前两页的预览。手动提问时默认附上本画板的目录，包括屏幕外的文件名、类型、页码、选中和可见状态以及文字块开头。助教每轮可按需读取最多两项资料，如指定页、缩小的图片、视频单帧、文字、表格或书页笔记。这些资料经同一服务转交给 To-Tokens。可在输入框上方关闭目录和按需读取。不会自动上传原文件。修改原件需要你确认预览。助教请求与 Google 登录和同步分开处理。助教只输出文字、表格和固定模板绘制的教学图。它不生成或编辑照片、肖像或私密图像，也不使用 Google API 生成内容。\n\nAI 自动命名默认关闭，可在设置的账户页单独开启。在线为新画板或通用名称的资料自动命名时，Goodnotebility 会将少量画板文字、文件名和必要的缩小预览发送给 To-Tokens，以生成标题。助教和命名均不会传送 Google 账号标识、Google 令牌或 Drive 目录清单。若当前画板已从 Drive 恢复，其内容在可见画面、附件或命名上下文中仍可能被纳入。'],
      ['渲染性能测试', '性能采样默认关闭。你在设置开始采样后，可查看本机统计，也可关闭上报。经开启的上报包含设备类别、渲染模式、版本、后端以及量化的性能直方图。我们用登录会话限制滥用，性能记录中不保存账号标识、画板内容、触笔坐标、压力或原始事件。性能记录保留 30 天。'],
      ['共享及 Google 数据的有限使用', 'Goodnotebility 使用 Google 提供身份验证、令牌交换和可选的 Drive 同步，使用 Cloudflare 传递网站流量及防止滥用，使用 To-Tokens 处理前述画布助教和命名请求。Cloudflare 可能处理 IP 地址和连接信息，并在需要时使用安全 Cookie。\n\nGoodnotebility 使用及向其他应用转移从 Google API 收到的信息时，遵守《Google API 服务用户数据政策》，包括“有限使用”（Limited Use）要求。我们仅使用 Google 数据提供上述用户可见的功能。我们不出售 Google 用户数据，也不将这些数据用于广告、信用评估或训练通用 AI 模型。我们不允许人工查看 Google 数据，除非你明确同意查看特定资料，或为安全调查、遵守法律而有必要。数据转移仅在提供你授权的功能，或符合 Google 政策的安全或法定义务时进行。'],
      ['安全、Cookie 和保留期限', '网站与 Google 的通信使用 HTTPS。登录 Cookie 设有 Secure、HttpOnly 和 SameSite 属性，有效期为 7 天。用于验证 OAuth 授权来源的临时 Cookie 和记录有效期为 10 分钟。服务器在以后的登录或授权时清理过期记录，退出登录会删除当前服务器会话。Google Drive 刷新令牌以 AES-256-GCM 加密保存，在你在线关闭同步时从活动数据库删除。\n\n本机副本保留至你删除内容或清除本站数据。Drive 同步记录（包括早期版本）可保留在你的应用数据目录中，直到你删除该目录。我们的助教服务器在请求期间处理问题与图像，应用数据库不保存这些请求的正文或预览。模型服务作为请求接收方另行处理收到的内容。网站基础日志可包含 IP 地址、时间、访问路径和浏览器信息，用于排障和安全防护，站点访问日志通常每日轮换并保留 14 份。'],
      ['撤销访问、导出及删除', '停止同步并删除 Goodnotebility 保存的 Drive 刷新令牌：在联网时打开「画板与账户」，关闭「Google Drive 自动同步」。然后可在 Google 账号的第三方连接设置中选择 Goodnotebility，撤销 Google 端的权限。仅关闭同步或退出登录不会删除已存在的云端和本机副本。\n\n删除云端副本：打开 Google Drive 的「设置 → 管理应用」，找到 Goodnotebility，删除隐藏的应用数据。请先关闭所有设备上的同步，并在画板的「文档」菜单中导出你希望留存的画板。删除云端应用数据不会清除其他设备的本机副本。\n\n删除本机副本：如需要，可在浏览器的站点设置里清除 miles.bar 的网站数据。此操作会移除该浏览器中的画板、导入文件、助教对话和登录记录，也可能影响 miles.bar 的其他功能。需要单独删除对话时，可在画布助教的「历史对话」中删除。'],
      ['政策更新与联系', '这份政策说明 Goodnotebility 的数据实践，适用于首页、个人画板、Google Drive 同步和画布助教。如果我们改变使用 Google 数据的方式，会先更新本政策和相关界面说明；需要同意时会重新征求你的同意。要访问、更正或删除 Goodnotebility 服务器上与你的账号有关的数据，或咨询隐私问题，可通过 Google 授权界面显示的用户支持邮箱联系维护者。请勿发送密码、授权码或访问令牌。'],
    ],
  },
  'zh-Hant': {
    title: '隱私權政策',
    intro: '本政策適用於 Goodnotebility（miles.bar/write）。我們使用 Google 帳戶識別碼讓你登入。登入時同時要求 Drive 權限。經你授權後，畫板預設同步至你自己的 Google Drive，你可以在設定中關閉同步。',
    operator: '由 Miles 維護',
    updated: '更新日期',
    openBoard: '在畫板中開啟',
    readOriginal: '閱讀原文',
    contents: '政策目錄',
    resources: '相關政策及資料管理',
    links: ['Google API 服務使用者資料政策', 'Google 隱私權政策', '管理 Google 第三方連結', 'Google Drive 設定', 'Cloudflare 隱私權政策', 'Miles 維護者主頁'],
    sections: [
      ['我們存取哪些 Google 資料', '使用 Google 登入時，Goodnotebility 要求 OpenID 和電郵權限（openid、email）。我們使用 Google 傳回的穩定帳戶識別碼（sub）辨識你、區隔個人畫板並建立登入工作階段。我們只在登入時用 Google 已驗證的電郵地址判斷你是否有權編輯共用更新日誌。使用者的電郵地址不寫入工作階段或畫板。登入不要求姓名、大頭貼、聯絡人或一般 Drive 檔案。你的 Google 密碼由 Google 處理。\n\nGoodnotebility 登入時同時要求 https://www.googleapis.com/auth/drive.appdata。你同意後，同步預設啟用。若你只同意登入權限，仍可使用本機畫板。可以在「設定」隨時啟用或關閉同步。權限僅能讀寫 Google Drive 中屬於 Goodnotebility 的私人應用程式資料資料夾（appDataFolder），無法存取一般 Drive 檔案或其他應用程式的資料夾。'],
      ['我們如何使用及儲存資料', 'Google 帳戶識別碼用於建立工作階段並區隔本機帳戶資料。伺服器儲存帳戶識別碼、工作階段憑證的雜湊值和到期時間。瀏覽器儲存經簽署的登入憑證，以便在工作階段有效期內離線開啟該帳戶在本機的畫板。\n\n啟用同步後，瀏覽器直接與 Google Drive 讀寫同步記錄，包括畫板名稱、筆跡、文字、批註、已匯入檔案及其原始資料，以及用於合併更改的版本和物件識別碼。此功能用於跨裝置備份、合併及還原個人畫板，Goodnotebility 伺服器不經手這些同步檔案。伺服器加密儲存授權帳戶的 Google Drive 更新權杖，按需向 Google 換取短期存取權杖並交給該帳戶的瀏覽器。'],
      ['本機畫板、助教和自動命名', '本機搜尋預設關閉。開啟後瀏覽器下載並快取辨識模型，在裝置上處理筆跡和文件。搜尋詞和索引不會傳送至伺服器或 Google Drive。關閉後可在搜尋設定中清除索引。主動插入畫板的辨識文字按一般畫板內容處理。\n\n個人畫板、已匯入檔案、助教對話及應用程式設定可保存在目前瀏覽器的 IndexedDB 或本機儲存空間。助教對話另存於本機。將助教輸出加入畫板時，輸出會成為畫板內容，啟用同步後也會隨畫板同步。首頁及公開政策畫板的試寫只留在目前頁面的記憶體。\n\n使用畫布助教時，你提交的問題、最近幾輪對話、當時可見畫布的截圖，以及所選附件預覽會經 Goodnotebility 傳給 To-Tokens（totokens.cc），用來產生回覆或畫板內容。長按啟動自動講解時，也會傳送可見畫面。多頁附件最多傳送前兩頁的預覽。手動提問時預設附上本畫板的目錄，包括畫面外的檔名、類型、頁碼、選取和可見狀態及文字區塊開頭。助教每輪可按需讀取最多兩項資料，例如指定頁面、縮圖、影片單幀、文字、表格或書頁筆記。這些資料會經同一服務轉交給 To-Tokens。可在輸入框上方關閉目錄及按需讀取。不會自動上傳原檔。修改原件需要你確認預覽。助教要求與 Google 登入和同步分開處理。助教只輸出文字、試算表和固定樣板繪製的教學圖。它不產生或編輯照片、人像或私密影像，也不使用 Google API 產生內容。\n\n在AI 自動命名預設關閉，可在設定的帳戶頁單獨開啟。線上為新畫板或名稱通用的資料自動命名時，Goodnotebility 會把少量畫板文字、檔名及所需的縮小預覽傳給 To-Tokens。助教和命名均不傳送 Google 帳戶識別碼、Google 權杖或 Drive 資料夾清單。若目前畫板由 Drive 還原，當中的資料仍可出現在可見畫面、附件或命名上下文中。'],
      ['渲染效能測試', '效能取樣預設關閉。在設定中開始取樣後，你可查看本機統計，也可關閉回報。回報包含裝置類別、渲染模式、版本、後端及量化的效能直方圖。我們以登入工作階段限制濫用，效能紀錄中不儲存帳戶標識、畫板內容、觸筆座標、壓力或原始事件。效能紀錄保留 30 天。'],
      ['共享與 Google 資料的有限使用', 'Goodnotebility 使用 Google 進行身分驗證、交換權杖及選用的 Drive 同步，以 Cloudflare 傳遞網站流量並防止濫用，並委由 To-Tokens 處理以上助教及命名請求。Cloudflare 可能處理 IP 位址與連線資訊，並在需要時使用安全性 Cookie。\n\nGoodnotebility 使用及向其他應用程式傳輸從 Google API 收到的資訊時，遵守《Google API 服務使用者資料政策》，包括「有限使用」（Limited Use）要求。我們只用 Google 資料提供上述使用者可見的功能，不出售 Google 使用者資料，亦不將這些資料用於廣告、信用評估或訓練通用 AI 模型。我們不允許人工查閱 Google 資料，除非你明確同意查看特定資料，或為安全調查或遵守法律而有必要。資料僅在提供你授權的功能，或符合 Google 政策的安全或法定義務時傳輸。'],
      ['安全、Cookie 與保留期限', '網站與 Google 的通訊使用 HTTPS。登入 Cookie 設有 Secure、HttpOnly 及 SameSite 屬性，有效期為 7 天。驗證 OAuth 授權來源的暫時 Cookie 及記錄有效期為 10 分鐘。伺服器會在之後登入或授權時清除過期紀錄，登出會刪除當前伺服器工作階段。Google Drive 更新權杖使用 AES-256-GCM 加密，並於你連線關閉同步時自使用中的資料庫刪除。\n\n本機副本保留至你刪除內容或清除網站資料。Drive 同步紀錄（包括舊版本）可以保留在應用程式資料資料夾，直到你刪除資料夾。助教伺服器在請求期間處理問題和圖片，應用程式資料庫不儲存請求正文或預覽。接收請求的模型服務會另行處理所收到的內容。網站基本記錄可包含 IP 位址、時間、存取路徑和瀏覽器資訊，用於故障排查及安全防護，網站存取記錄通常每日輪替並保留 14 份。'],
      ['撤銷存取、匯出及刪除', '要停止同步並刪除 Goodnotebility 儲存的 Drive 更新權杖，請在連線時開啟「畫板與帳戶」，關閉「Google Drive 自動同步」。你還可以在 Google 帳戶的第三方連結設定中選擇 Goodnotebility，撤銷 Google 端的權限。僅關閉同步或登出並不會刪除雲端或本機副本。\n\n要刪除雲端副本，請開啟 Google Drive 的「設定 → 管理應用程式」，找到 Goodnotebility 並刪除隱藏的應用程式資料。請先關閉所有裝置的同步並在畫板的「文件」選單中匯出你要保留的畫板。刪除雲端應用程式資料並不會清除其他裝置的本機副本。\n\n要刪除本機副本，可在瀏覽器的網站設定中清除 miles.bar 的網站資料。這會刪除目前瀏覽器的畫板、匯入檔案、助教對話和登入記錄，也可能影響 miles.bar 的其他功能。若只想刪除對話，可在助教的「歷史對話」中刪除。'],
      ['政策更新及聯絡', '本政策說明 Goodnotebility 首頁、個人畫板、Google Drive 同步及畫布助教的資料做法。如果我們改變使用 Google 資料的方式，會先更新本政策和相關介面說明，並在需要時重新徵求你的同意。若要存取、更正或刪除 Goodnotebility 伺服器上與你的帳戶相關的資料，或查詢隱私問題，請透過 Google 授權畫面上顯示的使用者支援電郵聯絡維護者。請勿傳送密碼、授權碼或存取權杖。'],
    ],
  },
  en: {
    title: 'Privacy Policy',
    intro: 'This policy applies to Goodnotebility (miles.bar/write). We use a Google account identifier to sign you in. Sign-in also asks for Drive permission. If you grant it, boards sync to your own Google Drive by default. You can turn sync off in Settings.',
    operator: 'Maintained by Miles',
    updated: 'Last updated',
    openBoard: 'Open in the board',
    readOriginal: 'Read the policy',
    contents: 'On this page',
    resources: 'Related policies and data controls',
    links: ['Google API Services User Data Policy', 'Google Privacy Policy', 'Manage Google third-party connections', 'Google Drive settings', 'Cloudflare Privacy Policy', 'Miles maintainer profile'],
    sections: [
      ['Google data we access', 'Google sign-in requests OpenID and email (openid, email). Goodnotebility uses the stable Google Account identifier (sub) returned by Google to identify your account, keep personal boards separate, and create a session. We only use your Google-verified email during sign-in to check whether you may edit shared release notes. Your email address is not stored in sessions or boards. We do not request your name, profile picture, contacts, or access to ordinary Drive files. Google handles your Google password.\n\nSign-in also requests https://www.googleapis.com/auth/drive.appdata. If you grant access, sync starts by default. If you grant only sign-in permissions, you can still use local boards. You can turn sync on or off in Settings at any time. This scope lets Goodnotebility access only its private application data folder (appDataFolder) in your Google Drive. It cannot access files in your regular Drive or other apps’ folders.'],
      ['How we use and store Google data', 'Goodnotebility uses your account identifier to create a session and separate local data by account. The server stores the account identifier, a hash of the session credential, and the session expiry. The browser keeps a signed receipt so it can open the account’s local boards offline while the session is valid.\n\nWith sync enabled, your browser reads and writes sync records directly in Google Drive. Records can include board titles, handwriting, text, annotations, imported files and their original data, plus object identifiers and versions needed to merge changes. We use these records to back up, merge and restore boards across your devices. The sync files do not pass through the Goodnotebility server. Our server stores an encrypted Drive refresh token for each authorized account and exchanges it with Google for short-lived access tokens used by that account’s browser.'],
      ['Local boards, the tutor, and automatic naming', 'On-device search is off by default. If enabled, your browser downloads and caches recognition models and processes ink and documents locally. Queries and indexes stay on your device. Turn search off to clear the index in Search settings. Recognized text you insert becomes ordinary board content.\n\nAI naming is off by default. You can enable it separately under Account in Settings. Personal boards, imported files, tutor conversations and app settings may be saved in your browser’s IndexedDB or local storage. Tutor conversation history is stored separately in the browser. Answers you add to a board become board content and sync if Drive sync is enabled. Practice marks on the homepage and public policy boards stay in page memory.\n\nWhen you use the canvas tutor, Goodnotebility sends your question, recent turns, a screenshot of the visible canvas, and previews of selected attachments to To-Tokens (totokens.cc) to generate an answer or requested board content. The hold gesture for automatic explanation also sends the visible canvas. For attachments with multiple pages, only previews of up to the first two pages are sent. Typed questions include the current board’s index by default, including offscreen filenames, types, page numbers, selection and visibility, and text block openings. The tutor may request up to two relevant items per question, such as a page, downsized image, video frame, text, table or book note. Goodnotebility forwards these to To-Tokens. You can disable index sharing and retrieval above the input. Original files are not automatically uploaded. You review and approve changes to existing items. Tutor requests are separate from Google sign-in and sync. The tutor outputs text, spreadsheets, and educational diagrams drawn from fixed templates. It does not generate or edit photographs, portraits, or intimate images, or use Google APIs to generate content.\n\nWhen the app automatically names a new board or a file with a generic name while online, it sends limited board text, filenames and any needed downsized previews to To-Tokens to generate titles. Neither feature sends your Google identifier, Google tokens, or a list of Drive files. If a board has been restored from Drive, its content can be included in the visible canvas, attachments or naming context.'],
      ['Rendering performance testing', 'Recording is off by default. When you start recording in Settings, you can view local statistics and turn off sharing. Shared reports contain device class, rendering mode, build, backends and bucketed performance histograms. A signed-in session limits abuse. Performance records do not retain account identifiers, board contents, stylus coordinates, pressure or raw events. We retain performance records for 30 days.'],
      ['Sharing and Google Limited Use', 'Goodnotebility uses Google for sign-in, token exchange and optional Drive sync, Cloudflare to deliver the site and protect against abuse, and To-Tokens for the tutor and automatic naming described above. Cloudflare may process IP addresses and connection metadata and use security cookies when needed.\n\nGoodnotebility’s use and transfer of information received from Google APIs to any other app will adhere to the Google API Services User Data Policy, including the Limited Use requirements. We use Google data only to provide the user-facing features described above. We do not sell Google user data or use it for advertising, credit decisions, or training general-purpose AI models. People may read Google data only when you explicitly agree to access to specific data, or when necessary to investigate a security issue or comply with the law. We transfer data only to provide a feature you authorize, or when necessary for security or legal obligations consistent with Google’s policy.'],
      ['Security, cookies, and retention', 'The site and its connections to Google use HTTPS. The sign-in cookie uses Secure, HttpOnly and SameSite attributes and expires after seven days. The temporary cookie and record that verify the OAuth request expire after ten minutes. Expired records are cleaned up as later sign-ins or authorization requests occur. Signing out deletes the current server session. Drive refresh tokens are encrypted with AES-256-GCM and removed from the active database when you turn off sync while online.\n\nLocal copies remain until you delete content or clear site data. Drive sync records, including earlier revisions, can remain in the app data folder until you delete it. Our tutor server handles questions and images for the duration of a request. The application database does not store the request text or previews. The model provider separately processes the content it receives. Website access logs can include IP address, time, path, and browser information for troubleshooting and security. The site access log is normally rotated daily, with 14 rotations retained.'],
      ['Revoke access, export or delete data', 'To stop sync and remove the Drive refresh token kept by Goodnotebility, open Boards and account while online and turn off Google Drive sync. You can also remove Goodnotebility from the third-party connections page in your Google Account to revoke access at Google. Turning off sync or signing out does not erase existing cloud or local copies.\n\nTo delete cloud copies, open Google Drive settings, choose Manage apps, find Goodnotebility and delete its hidden app data. Turn off sync on all your devices first, and use the board’s Documents menu to export any boards you want to keep. Deleting the Drive app data does not delete local copies on other devices.\n\nTo delete local copies, clear data for miles.bar in your browser’s site settings. This removes boards, imported files, tutor history and sign-in data from that browser and can affect other miles.bar features. To remove individual conversations, use the tutor’s chat history.'],
      ['Changes and contact', 'This policy covers the Goodnotebility homepage, personal boards, Drive sync and the canvas tutor. If we change how we use Google data, we will update this policy and the relevant in-app disclosures first, and ask for consent again when required. To access, correct or delete data associated with your account on the Goodnotebility server, or to ask a privacy question, contact the maintainer using the user support email shown on the Google authorization screen. Never send passwords, authorization codes or access tokens.'],
    ],
  },
} as const satisfies Record<Language, PolicyCopy & {
  intro: string; operator: string; updated: string; openBoard: string; readOriginal: string;
  contents: string; resources: string; links: readonly string[];
}>;

export const privacyLinks = [
  'https://developers.google.com/terms/api-services-user-data-policy',
  'https://policies.google.com/privacy',
  'https://myaccount.google.com/connections',
  'https://drive.google.com/drive/settings',
  'https://www.cloudflare.com/privacypolicy/',
  'https://github.com/duyufansh2008',
] as const;

export const privacyPath = '/write/Privacy';
export const privacyBoardPath = privacyPath+'/board.html';
