# iPhone / iPad 使用教程的范围

首次打开先呈现书架：「新建笔记本」直接可用，其后是可选的「使用教程」和本机隐私说明，不会自动弹出教程。看过此邀请后，下次启动不会重复展示；可随时前往「设置 → 关于 → 使用教程」。五页各回答一个问题，手势、分享方式和可选功能放在可展开的短说明里。所有插图都用合成示例，不读取用户的画板、录音或助教记录。

| 课堂任务 | 本版已有的行为 | 核对入口（MilesWrite/） |
| --- | --- | --- |
| 新建、写、移动纸面 | 首页新建分页笔记；Apple Pencil 写入；单指书写可选；捏合缩放；页缩略图和纸张设置 | App/HomeView.swift、Canvas/NoteControls.swift、Ink/BrushPalette.swift、Settings/SettingsScreen.swift |
| 把知识写在讲义上 | 分页笔记导入 PDF 后按页插入；无限画板先放置资料；可导入图片、扫描支持的设备文档；分页笔记与原 PDF 分别导出 | Canvas/DeskActions.swift、Canvas/DeskControls.swift、Documents/FilePanel.swift |
| 留题、订正、回原处 | 套索选择的是手写笔迹，不是随便画一个圈；进入「加入题目本」后保存；复习卡可打开仍在书架中的原画板 | Canvas/DeskControls.swift、Assistant/QuestionBoard.swift、Assistant/TutorMistakes.swift |
| 找课堂里写过的词 | 从书架按词搜索未归档笔记，点结果定位；手写搜索需要开启并完成识别。可选图片识别、索引和系统搜索不等于默认扫描所有内容 | Search/SearchView.swift、Settings/SettingsScreen.swift、App/StudyAccess.swift |
| 留存、分享、接着写 | 每块画板可单独导出可编辑 .mwpk，重新导入创建新画板；PDF/PNG 是分享格式，不是本机所有数据的备份 | Documents/FilePanel.swift、Canvas/DeskActions.swift、Storage/BoardStore.swift |
| 按需探索 | 还支持录音与转写、题目复习、助教、公式和函数图工具、画板分类及最近移除恢复等。助教有自己的配置和外部传输许可；部分录音/识别功能受系统可用性、权限或资源影响 | Assistant/AssistantPanel.swift、Assistant/TutorModelSettings.swift、Ink/GraphStudio.swift、Documents/FilePanel.swift、Settings/SettingsScreen.swift |

不引导用户登录，不声称已有跨云自动备份、默认联网或 Apple 本机模型。从教程中途离开（包括下滑关闭）后，在「设置 → 关于 → 使用教程」会接着上次那一课。最后一页点完成后，下次从第一课重看。只在本机保留一个章节编号，不保存笔记内容。首次提示不会代替隐私确认；未点「知道了」时，书架仍保留不阻塞操作的隐私说明。教程及其隐私说明都不授予任何外部 AI 数据权限。已有安装的判断只查看本机标记或已知文件是否存在，不读取笔记。旧用户不会自动进入教程。

**交互动效**：实际手势对应可见结果：墨迹出现后加高亮、讲义划线后加批注、套索收进复习卡、搜索词命中、可编辑副本回到画板。每次展示只播放一次，非当前页或后台没有循环；减少动态效果或应用省电模式显示完成画面。文字按系统字号排版，讲解独立于动画，支持 VoiceOver。

设计依据：[Apple Onboarding](https://developer.apple.com/design/human-interface-guidelines/onboarding)、[SwiftUI Animations](https://developer.apple.com/documentation/swiftui/animations)、[Reduce Motion](https://developer.apple.com/documentation/swiftui/environmentvalues/accessibilityreducemotion)。

**验证边界**：新增 XCTest 源码覆盖首次、升级和已展示状态；首次启动 UI 测试覆盖直接新建、主动打开后跳过、完成五课及各自重新启动，原设置重播测试更正了「关于」入口。交付前仅检查源码、语言资源和 Swift 语法；未运行 Xcode、XCTest、模拟器、真机或打包。在有授权的设备测试时，请分别以新安装和升级测试，检查 iPhone 窄屏及 iPad 分屏、加大字体、VoiceOver、减少动态效果和后台/前台切换。
