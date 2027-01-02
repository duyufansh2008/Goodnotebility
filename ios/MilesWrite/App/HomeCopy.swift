// Source copy: src/app/home.ts. Cloud consent describes the iOS opt-in behavior.
struct HomeCopy {
    let headline: String
    let intro: String
    // Native introduction resumes the current real board; the practice canvas is separate.
    let openCurrentBoard: String
    let demo: String
    let paperTitle: String
    let paperNote: String
    let featureTitle: String
    let cards: [(String, String)]
    let openWorkspace: String
    let useTitle: String
    let googleUse: String
    let tutorTitle: String
    let tutorUse: String
    let cta: String
    let google: String
    let privacy: String
    let terms: String
    let boards: String
    let create: String
    let blank: String
    let local: String
    let cloud: String
    let guest: String
    let introMenu: String
    let shelfUncategorized: String
    let shelfCategorySystem: String
    let shelfCategoryCustom: String

    static let simplified = HomeCopy(
        headline: "让想法跃然纸上。",
        intro: "Goodnotebility 是一款开源手写笔记应用。用 Apple Pencil、手指或鼠标写笔记、绘制示意图，或在 PDF、Word 和 PowerPoint 上批注。",
        openCurrentBoard: "打开当前画板",
        demo: "临时试写画板（不会保存）",
        paperTitle: "一笔，新的想法",
        paperNote: "沿着曲线写下你的批注",
        featureTitle: "从第一笔到下一步",
        cards: [
            ("手写与绘图", "铅笔与荧光笔随手切换。停笔后若出现整形提示，点「停笔整形」整理形状；双指缩放查看细节。"),
            ("在资料上批注", "打开 PDF、照片、Word 与 PowerPoint，直接在页面上圈画和记笔记。"),
            ("边写边问", "把画板上的公式或图交给助教，再把解答带回画板。")
        ],
        openWorkspace: "打开个人画板",
        useTitle: "Google 登录和 Drive 同步",
        googleUse: "公开介绍和试写无需登录。Google 登录使用账号标识建立会话，并用已验证的电子邮件判断能否编辑共享更新日志。你可以授予 Drive 应用数据权限。本机画板只有在你选择上传或开启自动备份后才会写入 Drive。",
        tutorTitle: "画布助教的用途",
        tutorUse: "助教提供学习讲解、文字、表格和结构化教学图。它不生成、修改或分发照片、肖像或未经当事人同意的私密图像。Google API 仅用于登录和可选同步，不用于这些活动。",
        cta: "打开你的画板",
        google: "使用 Google 账户登录",
        privacy: "隐私权政策",
        terms: "服务条款",
        boards: "我的画板",
        create: "新建画板",
        blank: "空白画板",
        local: "本机画板 · 可选登录", cloud: "账号画板 · 云端设置", guest: "游客画板 · 返回账号", introMenu: "产品介绍与试写",
        shelfUncategorized: "未分类", shelfCategorySystem: "系统", shelfCategoryCustom: "自建"
    )

    static let traditional = HomeCopy(
        headline: "讓想法躍然紙上。",
        intro: "Goodnotebility 是一款開源手寫筆記應用程式。用 Apple Pencil、手指或滑鼠寫筆記、畫示意圖，或在 PDF、Word 和 PowerPoint 上批註。",
        openCurrentBoard: "開啟目前畫板",
        demo: "臨時試寫畫板（不會儲存）",
        paperTitle: "一筆，新的想法",
        paperNote: "沿著曲線寫下你的批註",
        featureTitle: "從第一筆到下一步",
        cards: [
            ("手寫與繪圖", "隨手切換鉛筆與螢光筆。停筆後若出現整形提示，點「停筆整形」整理形狀；雙指縮放查看細節。"),
            ("在資料上批註", "開啟 PDF、照片、Word 與 PowerPoint，直接在頁面上圈畫和寫筆記。"),
            ("邊寫邊問", "把畫板上的公式或圖交給助教，再把解答帶回畫板。")
        ],
        openWorkspace: "開啟個人畫板",
        useTitle: "Google 登入及 Drive 同步",
        googleUse: "公開介紹和試寫無需登入。Google 登入會使用帳號識別碼建立工作階段，並用已驗證的電子郵件判斷能否編輯共享更新日誌。你可以授予 Drive 應用程式資料權限。只有在你選擇上傳或開啟自動備份後，才會將本機畫板寫入 Drive。",
        tutorTitle: "畫布助教的用途",
        tutorUse: "助教提供學習講解、文字、試算表和結構化教學圖。它不產生、修改或散布照片、人像或未經當事人同意的私密影像。Google API 僅用於登入和選用同步，不用於這些活動。",
        cta: "打開你的畫板",
        google: "使用 Google 帳戶登入",
        privacy: "隱私權政策",
        terms: "服務條款",
        boards: "我的畫板",
        create: "新增畫板",
        blank: "空白畫板",
        local: "本機畫板 · 可選登入", cloud: "帳號畫板 · 雲端設定", guest: "訪客畫板 · 返回帳號", introMenu: "產品介紹與試寫",
        shelfUncategorized: "未分類", shelfCategorySystem: "系統", shelfCategoryCustom: "自訂"
    )

    static let english = HomeCopy(
        headline: "Let ideas take shape.",
        intro: "Goodnotebility is an open-source app for handwritten notes and document annotation. Use Apple Pencil, a finger or a mouse to take notes, draw diagrams and mark up PDF, Word and PowerPoint files.",
        openCurrentBoard: "Open current board",
        demo: "Temporary practice board (not saved)",
        paperTitle: "An idea takes shape",
        paperNote: "Try adding a note to the curve",
        featureTitle: "From the first stroke",
        cards: [
            ("Write and draw", "Switch between pencil and highlighter. When a shape hint appears after you lift the pen, tap Snap to Shape to tidy it, and pinch to zoom in."),
            ("Mark up documents", "Open a PDF, photo, Word or PowerPoint file and write directly on the page."),
            ("Ask as you write", "Show the tutor a diagram or equation on your canvas, then bring its answer back onto the board.")
        ],
        openWorkspace: "Open personal boards",
        useTitle: "Google sign-in and Drive sync",
        googleUse: "Try the canvas without signing in. Google sign-in uses your account ID for the session and your verified email to check permission to edit the shared journal. Granting Drive app data access lets you choose which boards to upload or back up automatically.",
        tutorTitle: "What the canvas tutor does",
        tutorUse: "The tutor explains learning material and creates text, spreadsheets and structured educational diagrams. It does not create, edit or distribute photos, portraits or non-consensual intimate imagery (NCII). Google APIs are used only for sign-in and optional sync, never for these activities.",
        cta: "Open your board",
        google: "Sign in with Google",
        privacy: "Privacy Policy",
        terms: "Terms of Service",
        boards: "My boards",
        create: "New board",
        blank: "Blank board",
        local: "On this device · Sign in", cloud: "Account boards · Drive", guest: "Guest boards · Return to account", introMenu: "Introduction and practice",
        shelfUncategorized: "Uncategorized", shelfCategorySystem: "System", shelfCategoryCustom: "Custom"
    )

    static var active: HomeCopy {
        switch JournalLanguage.system.effective {
        case .english: return .english
        case .traditional: return .traditional
        default: return .simplified
        }
    }
}
