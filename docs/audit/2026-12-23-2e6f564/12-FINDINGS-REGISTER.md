# 12 · 发现登记表（iOS 范围）

基线：`main@2e6f564fce4ed88f3f224c7fcbb8cf37a3b333b2`。

本表是全部发现的唯一编号来源。严重度已套用主审复核后的修正，修正记录见 [13 章](13-AUDIT-COVERAGE-AND-LIMITATIONS.md#四主审修正记录)。

**严重度**：P0 数据丢失、严重隐私或核心功能不可用；P1 明显影响日常学习、书写性能、可靠性或主要流程；P2 有明确收益的体验、架构、维护或效率改进；P3 低影响或长期优化。

**证据状态**：实测（有数据，附口径）、源码确认（已读完整调用链）、有证据未复现、理论风险、需真机或额外权限验证、证据不足、已撤回。

**本轮未发现已确认的 P0。** 最接近的是 DATA-01（录音草稿保留，不丢数据）和 FLOW-03（录音中断，已有草稿保护）。

本表描述审计基线。#439 已将可证明基线的连续 PDF 页码变化纳入增量保存，详见[实施状态和实测值](14-IMPLEMENTATION-STATUS.md)。详细证据见 `evidence/` 下各线笔记。

## 数据、保存与恢复

| 编号 | 严重度 | 证据状态 | 摘要 | 主要位置 | 详细 |
|---|---|---|---|---|---|
| DATA-01 | P2 | 有证据未复现 | 录音 commit 因非容量原因失败时，切本门禁只看正文保存状态，用户可无提示离开；草稿未丢 | `App/WritingDesk.swift:129`，`Canvas/CanvasController.swift:92-98`，`Storage/RecordingSession.swift:691` | [05](05-DATA-INTEGRITY-AND-PRIVACY.md)，`evidence/data.md` |
| DATA-02 | — | **已撤回** | 数据线曾判定 #325 已被反证；反证检查的是 `publishPage`，未覆盖真实保存路径。该结论撤回，见 PERF-06 | — | [13](13-AUDIT-COVERAGE-AND-LIMITATIONS.md#四主审修正记录) |
| DATA-03 | P3 | 源码确认 | 普通（非页工具栏）单页 PDF 导入仍用完成时的当前页 | `Documents/DeskImport.swift` | `evidence/data.md` |
| DATA-04 | P3 | 理论风险 | 同步改名与正文安装非原子；回滚失败时标题与正文可能不一致 | `Sync/`，`Storage/Library.swift` | `evidence/data.md` |
| DATA-05 | P2 | 待核实 | 共享 PDF 目录无回收代码，删除语义未核实 | `Storage/BoardArchive.swift:33-50` | `evidence/data.md` |
| DATA-06 | P2 | 源码确认（有意设计） | 切本/离开画板等需要成功否决权的路径仍使用同步 `save()`（`writer.sync`）等待完整检查点；`WritingDesk` 非活跃阶段调用 `saveForInactivity()`，请求后台任务后异步保存，令牌不可用时回退同步 `save()`（与 PERF-03 同源） | `Canvas/CanvasSaving.swift:312-366`，`App/WritingDesk.swift:148` | [02](02-PERFORMANCE-AND-ENERGY.md)，[05](05-DATA-INTEGRITY-AND-PRIVACY.md) |
| DATA-07 | P3 | 源码确认 | 录音对象上限硬编码 10000，与 `blockLimit` 不一致，当前不可见 | `evidence/data.md` | `evidence/data.md` |

## 性能与能耗

| 编号 | 严重度 | 证据状态 | 摘要 | 主要位置 | 详细 |
|---|---|---|---|---|---|
| PERF-01 | P1 | 源码确认；成本未测 | 完整检查点触发面较宽：普通 pen/marker 在 `mayAppend`（使用中/结算中、笔数增加、非撤销/重做）时走增量；橡皮与其他笔型、撤销/重做、工具与笔型切换、纸张切换、文字编辑、页面操作、PDF `trackPDFPage`/页码变化和默认 `changed()` 走完整检查点。`changed(navigation: true)` 未传 `incremental`，仍清空基线并完整保存 | `Canvas/CanvasInkInput.swift:369-390`，`Canvas/CanvasSaving.swift:104-122` | [02](02-PERFORMANCE-AND-ENERGY.md) |
| PERF-02 | P1 | 源码确认；字节与内存未测 | 默认 `shareLocalPDF=false`，PDF 原件（单个最大 128 MB）内联进每个完整检查点 | `Settings/SettingsScreen.swift:96`，`Storage/BoardStore.swift:229`，`Storage/BoardArchive.swift:160-170` | [02](02-PERFORMANCE-AND-ENERGY.md) |
| PERF-03 | P2（由 P1 下调） | 源码确认（有意设计） | 切本/离开画板等需要否决权的路径用同步 `save()` 阻塞调用线程；`WritingDesk` 非活跃阶段通过 `saveForInactivity()` 请求后台任务并异步保存，令牌不可用时回退同步 `save()`。同步屏障为数据安全保留 | `Canvas/CanvasSaving.swift:312-366` | [02](02-PERFORMANCE-AND-ENERGY.md) |
| PERF-04 | P2 | 源码确认；成本未测 | `drawing` 访问器对非分页笔记总是复制整幅墨迹 | `evidence/perf.md` | `evidence/perf.md` |
| PERF-05 | P2 | 源码确认；`PKDrawing ==` 成本未知 | 每次抬笔做整幅比较与整数组桥接 | `evidence/perf.md` | `evidence/perf.md` |
| PERF-06 | P2（内联 PDF 时影响上升） | 源码确认 | 连续 PDF 滚动停止并跨页时，`trackPDFPage()` 调用默认参数的 `changed()`，即整本保存。**确认 #325** | `Canvas/CanvasViewport.swift:225-229`，`Canvas/CanvasDocuments.swift:6-12`，`Canvas/CanvasSaving.swift:104-116` | [02](02-PERFORMANCE-AND-ENERGY.md) |
| PERF-07 | P2 | 源码确认；频率未测 | 平移与缩放期间的视口保存造成状态抖动；长时间平移周期性整本保存 | `Canvas/CanvasViewport.swift:118-144` | `evidence/perf.md` |
| PERF-08 | P2 | 源码确认；重算次数未测 | 控制器整体作为 `ObservableObject` 被观察，滚动时逐帧更新覆盖层 | `evidence/perf.md` | `evidence/perf.md` |
| PERF-09 | P2 | 源码确认；`Data ==` 成本未知 | PDF 栅格器对整文件做 SHA256，并串行化 | `evidence/perf.md` | `evidence/perf.md` |
| PERF-10 | P2（可能降 P3） | 源码确认；成本未知 | 每帧对每个可见 PDF 页做 `Data` 比较 | `evidence/perf.md` | `evidence/perf.md` |
| PERF-11 | P2 | 源码确认（周期）；网络与耗电未测 | 前台后台轮询以 15–30 秒周期唤醒，且含网络请求；是否每次都发请求待验证 | `evidence/perf.md` | `evidence/perf.md` |
| PERF-12 | — | **已撤回** | 原判断「打开笔记时主线程绑定收据会阻塞于写入队列」不成立：绑定只在未就绪时执行（`Canvas/CanvasController.swift:507-510,523,542,651`），此时写入受 `ready` 门控（`Canvas/CanvasSaving.swift:106,313,355`），写入队列为空，没有等待 | — | [13](13-AUDIT-COVERAGE-AND-LIMITATIONS.md#四主审修正记录) |
| PERF-13 | P2 | 源码确认；书架成本未测 | 书架缩略图缓存未命中时解码整本墨迹 | `evidence/perf.md` | `evidence/perf.md` |
| PERF-14 | P2（深色纸用户）/ P3 | 源码确认；成本未测 | 深色纸原色映射在安装与保存时对全部笔画做 O(N) 遍历 | `evidence/perf.md` | `evidence/perf.md` |
| PERF-15 | P2（架构） | 源码确认；收益未测 | 自研采样管线与 PencilKit 有重复几何；建议收窄而非删除 | `Ink/PencilTrace.swift`，`Ink/InkModel.swift` | [01](01-PRODUCT-AND-ARCHITECTURE.md) |
| PERF-16 | P2（流程） | 源码与仓库文档确认 | 原生没有性能门禁，XCTest 中没有画布、笔迹、保存的性能用例 | `docs/`，`ios/MilesWriteTests/` | [07](07-TESTING-AND-COVERAGE.md) |
| PERF-17 | P3 | 源码确认；影响可能很小 | 每个滚动帧有集合分配与整幅可见性计算 | `evidence/perf.md` | `evidence/perf.md` |
| PERF-18 | P2（待测） | 源码确认；内存未测 | 每个可见对象一个 `UIHostingController` | `evidence/perf.md` | `evidence/perf.md` |
| PERF-19 | P3（未深入） | 源码确认 | 图形对象在主线程光栅化，并在 SwiftUI 更新中执行 | `evidence/perf.md` | `evidence/perf.md` |

## 界面与交互

| 编号 | 严重度 | 证据状态 | 摘要 | 主要位置 | 详细 |
|---|---|---|---|---|---|
| UX-01 | P1 | 源码确认 | 录音中打开题目本或资料，弹出「结束当前录音再打开？」，查看与停止录音被绑定 | `App/DeskPresentation.swift:183` | [03](03-UI-UX-AUDIT.md) |
| UX-02 | P2 | 源码确认 | 纸张笔记「页面缩略图」同时出现两个按钮 | `evidence/ux.md` | [03](03-UI-UX-AUDIT.md) |
| UX-03 | P2 | 源码确认 | 文件面板与「更多操作」菜单功能重复 | `Documents/FilePanel.swift` | [03](03-UI-UX-AUDIT.md) |
| UX-04 | P1 | 源码确认 | 备份、导出、恢复入口分散在文件面板、设置和教程中，名称不一致 | `Documents/FilePanel.swift:223` | [03](03-UI-UX-AUDIT.md) |
| UX-05 | P1 | 源码确认 | 同一概念多名称（笔记、画板、笔记本、白板、无限白板）；助教用本地化显示名做业务判断 | `Assistant/AssistantTools.swift:676-686` | [03](03-UI-UX-AUDIT.md)，[06](06-CODE-QUALITY.md) |
| UX-06 | P3（由 P2 下调） | 源码确认 | 首页文案写「长按笔尾整理形状」，但实际机制是停笔后出现 hold 提示再确认。功能存在，描述错误 | `App/HomeCopy.swift:40`，`Ink/StrokeAssist.swift` | [03](03-UI-UX-AUDIT.md) |
| UX-07 | P1 | 源码确认 | 教程指令与真实按钮名不一致：「导入本机文件」在界面中不存在，备份入口名称也已变化 | `Settings/SettingsTutorial.swift:67,70`，`Documents/FilePanel.swift:111,223` | [03](03-UI-UX-AUDIT.md) |
| UX-08 | P1 | 源码确认（主审已复核） | 「添加文字」与文字工具是两套编辑器 | `Canvas/DeskActions.swift:95-104` | [03](03-UI-UX-AUDIT.md) |
| UX-09 | P1 | 源码确认（主审已复核） | 题目本（12 个筛选，含题目网格、手写板、添加/编辑/搜索/知识点关联）与错题本（`wasWrong \|\| isCard`，全部/待复习，复习与助教加入流程）共享存储与账本，但筛选、复习行为与内容范围不同；保留两者能力，入口收敛须先满足全部语义 | `Assistant/QuestionBoard.swift:19-22`，`Assistant/TutorMistakes.swift:258-405` | [03](03-UI-UX-AUDIT.md) |
| UX-10 | P2 | 源码确认 | 学生设置中暴露开发者诊断（如 FPS） | `Settings/SettingsScreen.swift` | [03](03-UI-UX-AUDIT.md) |
| UX-11 | P2 | 源码确认 | 设置页信息架构混杂，8 页、约 25 个控件 | `Settings/SettingsScreen.swift:20` | [03](03-UI-UX-AUDIT.md) |
| UX-12 | P2 | 源码确认 | 「选择」与「套索」两个选择工具并列 | `evidence/ux.md` | [03](03-UI-UX-AUDIT.md) |
| UX-13 | P2 | 源码确认 | 工具栏与按钮命名不清 | `evidence/ux.md` | [03](03-UI-UX-AUDIT.md) |
| UX-14 | P2 | 源码确认 | 讲义「保留整份」需要两步确认 | `App/DeskPresentation.swift:189`，`Documents/DeskImport.swift:284-289` | [03](03-UI-UX-AUDIT.md) |
| UX-15 | P2 | 源码确认 | 工具栏与顶部浮层的密度偏高 | `evidence/ux.md` | [03](03-UI-UX-AUDIT.md) |
| UX-16 | P2 | 覆盖不足，需真机 | iPhone 适配薄弱 | `evidence/ux.md` | [03](03-UI-UX-AUDIT.md) |
| UX-17 | P3 | 需逐项确认 | 危险操作的可撤销性需逐项确认 | `evidence/ux.md` | [03](03-UI-UX-AUDIT.md) |
| UX-18 | P3 | 源码确认 | 书架卡片不显示日期；笔记数据模型不含日期字段，无法区分最近编辑 | `App/PersonalShelf.swift`，`Storage/Library.swift:7-17` | [03](03-UI-UX-AUDIT.md) |

## 学生场景与导出

| 编号 | 严重度 | 证据状态 | 摘要 | 主要位置 | 详细 |
|---|---|---|---|---|---|
| FLOW-01 | P2（由 P1 下调） | 理论风险，需渲染验证 | 带 `/Rotate` 的 PDF 单附件批注导出，变换是否叠加页面旋转未证实；基线已有未旋转整本像素与单附件结构断言，#462 补旋转页测试。`pageSize` 已处理旋转，问题只在渲染变换 | `Documents/DocsRender.swift:514-520`，`Documents/DocsImport.swift:411-413` | [04](04-STUDENT-USER-JOURNEYS.md) |
| FLOW-02 | P2 | 需真机测文件大小与清晰度 | 整本 PDF 导出的笔迹为位图；单附件导出为矢量注释，两种行为不一致 | `Canvas/NotePages.swift:306-345` | [04](04-STUDENT-USER-JOURNEYS.md) |
| FLOW-03 | P1（产品决策） | 源码确认 | 应用离开前台即暂停录音；主应用后台模式只有 `processing`，没有 `audio` | `App/WritingDesk.swift:145-150`，`Info.plist:7` | [04](04-STUDENT-USER-JOURNEYS.md) |
| FLOW-04 | P2 | 源码确认 | 切换笔记时，上一段录音的写入失败提示随旧画板实例丢失（Issue #359 机制） | `evidence/flow.md` | [04](04-STUDENT-USER-JOURNEYS.md) |
| FLOW-05 | P2 | 源码确认 | 首次书架的「知道了」同时撤掉使用教程入口（Issue #381 确认） | `Settings/SettingsTutorial.swift:118-145` | [04](04-STUDENT-USER-JOURNEYS.md) |
| FLOW-06 | P2 | 源码确认（残留） | 无 picker 的单页插入仍使用当前页（Issue #378 残留） | `evidence/flow.md` | [04](04-STUDENT-USER-JOURNEYS.md) |
| FLOW-07 | P2 | 源码确认 | 录音写盘失败（如磁盘满）直接显示系统原始描述，未映射为存储空间指引 | `Storage/RecordingSession.swift` | [04](04-STUDENT-USER-JOURNEYS.md) |
| FLOW-08 | P3 | 风险记录 | 录音写入跟不上时直接结束录音（已有保护） | `Storage/Recording.swift` | [04](04-STUDENT-USER-JOURNEYS.md) |
| FLOW-09 | P3 | 源码确认 | 书架打开或新建笔记前的保存失败，只显示系统通用描述；`saveCurrent()` 只返回成功与否，失败原因没有传出 | `App/HomeView.swift:9,20`，`App/PersonalShelf.swift:558` | [04](04-STUDENT-USER-JOURNEYS.md) |
| FLOW-10 | P3 | 源码确认 | 清空文字框后离开输入（含切换工具）即删除该文字对象，可撤销；注释写明这是设计意图，界面没有即时提示 | `Canvas/CanvasTextEditing.swift:401-432`，`Canvas/CanvasController.swift:192-194` | [04](04-STUDENT-USER-JOURNEYS.md) |
| FLOW-11 | P3 | 源码确认（F09 部分改善） | 参考讲义默认为图片模式，VoiceOver 只读到「只读快照」标签；阅读文字需手动切换，且阅读模式不含手写笔迹。快照区域不显示拍摄或更新时间 | `App/NotebookReference.swift:224,242-251,440-471` | [04](04-STUDENT-USER-JOURNEYS.md) |
| FLOW-12 | P2 | 源码确认（机制），未设备复现 | 手绘圈选的题目以世界坐标记录来源；分页重排会移动笔迹，但不更新题目来源，「回原题」可能落到其他页（#357 机制）。PDF 锚点使用页内坐标，不受影响 | `Assistant/DeskQuestions.swift:106`，`Assistant/QuestionIntake.swift:311`，`Canvas/DeskNavigation.swift:91-94`，`Canvas/NotePages.swift:90-100`，`Canvas/CanvasPages.swift:298-301` | [04](04-STUDENT-USER-JOURNEYS.md) |
| FLOW-13 | P3 | 源码确认 | 助教面板的错题卡回原题时没有传递页内坐标标志，PDF 锚点只定位到页中心、不高亮原题；页码是正确的 | `Assistant/DeskTutor.swift:91-95`，`Assistant/TutorMistakes.swift:395-405`，`Canvas/DeskNavigation.swift:65,103-108` | [04](04-STUDENT-USER-JOURNEYS.md) |
| FLOW-14 | P3 | 源码确认 | 离线提问只显示「无法连接模型接口，请检查网络和地址」，未提示可用的本机学习或本机模型；语音包的失败文案只说「下载或校验失败，请重试」，手写包则提示检查无线局域网 | `Assistant/AssistantService.swift:891`，`Storage/SpeechNotes.swift:140,145`，`Search/DigitalInkReader.swift:121` | [04](04-STUDENT-USER-JOURNEYS.md) |

## AI 助教、题目本与搜索

| 编号 | 严重度 | 证据状态 | 摘要 | 主要位置 | 详细 |
|---|---|---|---|---|---|
| AI-01 | P2 | 源码确认；行为未实跑 | 助教写回的「撤销助教操作」入口只存于视图状态，切换对话即丢失；写入仍注册系统撤销栈 | `Assistant/AssistantPanel.swift:54,473,863,930`，`Canvas/CanvasEditing.swift:149-171` | [05](05-DATA-INTEGRITY-AND-PRIVACY.md) |
| AI-02 | P3（由 P2 下调） | 源码确认 | 题目本删除为硬删除；确认文案写明「题目和复习记录将被移除」，缺「不可恢复」说明。source receipt 为有意保留 | `Assistant/TutorMistakes.swift:1185-1189`，`Assistant/QuestionLedger.swift:425-440` | [05](05-DATA-INTEGRITY-AND-PRIVACY.md) |
| AI-03 | P3 | 需真机验证 | 题目本 WAL/SHM 文件保护只对已存在的文件生效 | `Assistant/QuestionLedger.swift:185-196` | [05](05-DATA-INTEGRITY-AND-PRIVACY.md) |
| AI-04 | — | **已撤回** | 「第三方中转未点名」不成立，隐私政策已点名 | — | [13](13-AUDIT-COVERAGE-AND-LIMITATIONS.md#四主审修正记录) |
| AI-05 | P3 | 源码推演 | 助教缓存仅在内存中，首问失败后关闭再开无法重试原计划（Issue #355） | `evidence/ai.md` | [05](05-DATA-INTEGRITY-AND-PRIVACY.md) |
| AI-06 | — | **已撤回** | 原判断「范围外笔记完成识别时清空当前搜索结果」（Issue #369）不成立：范围外笔记的索引完成事件返回 nil，不触发重跑（`Search/SearchView.swift:211-216,383-388`）。同一范围内的同类清空见 AI-13 | — | [13](13-AUDIT-COVERAGE-AND-LIMITATIONS.md#四主审修正记录) |
| AI-07 | P3 | 源码确认（范围收窄） | 关闭手写搜索后，已开始的当前行仍会完成识别；后续行在 `checkPower()` 的取消检查处停止。Issue #390 所述「下一行」不成立 | `Search/SearchIndex.swift:769-770`，`Search/SearchModel.swift:30-36` | [04](04-STUDENT-USER-JOURNEYS.md) |
| AI-08 | P3 | 源码推演（条件性） | 编辑命中文字框后返回搜索结果：若命中点位置变化，恢复定位失效，结果列表仍在（Issue #397）。未设备复现 | `Search/SearchView.swift:124-131,138-141` | [04](04-STUDENT-USER-JOURNEYS.md) |
| AI-09 | P3 | Issue 已登记；未复现 | 从笔记返回书架时未结束朗读（Issue #399） | `evidence/ai.md` | [04](04-STUDENT-USER-JOURNEYS.md) |
| AI-10 | P3（由 P2 下调） | 源码确认 | 名称建议在界面发送空 `context` 时依赖截图；文案与实际行为略有出入。作者自判不构成缺陷 | `Canvas/DeskTutor.swift:121-124` | [05](05-DATA-INTEGRITY-AND-PRIVACY.md) |
| AI-11 | P3 | 待核实 | 服务端 `ask` 路由的访问日志内容待核实 | `evidence/ai.md` | [05](05-DATA-INTEGRITY-AND-PRIVACY.md) |
| AI-12 | P3（产品决策，初判 P2） | 源码确认 | 手写搜索默认关闭。「全部来源」且手写与图片均未开启时，结果页没有覆盖提示；无结果时只给出「启用手写搜索」按钮，不说明未搜索手写内容。是否默认开启属于产品决策（D13） | `Search/SearchView.swift:184,244-246,303-308` | [04](04-STUDENT-USER-JOURNEYS.md) |
| AI-13 | P3（初判 P2） | 源码确认（机制），频率未测 | 「所有画板」范围下，任一范围内笔记完成索引都会递增搜索版本、重跑并清空当前结果；点击结果时可能因此取消跳转。与 Issue #369 同类，但发生在同一范围之内 | `Search/SearchView.swift:211-216,383-388,478-481`，`Search/SearchIndex.swift:423,453,579` | [04](04-STUDENT-USER-JOURNEYS.md) |
| AI-14 | P3 | 源码确认 | 「已收录」的撤销入口只存于当前编辑器的状态；关闭编辑器后不能在编辑器内撤销，需到题目本删除 | `App/WritingDesk.swift:12`，`Assistant/DeskQuestions.swift:11`，`Canvas/DeskControls.swift:63-76` | [04](04-STUDENT-USER-JOURNEYS.md) |

## 测试体系

| 编号 | 严重度 | 证据状态 | 摘要 | 主要位置 | 详细 |
|---|---|---|---|---|---|
| TEST-02 | P3（由 P1 下调） | 源码确认 | IntegrationTests 计划排除 15 个顶层类，全部在其他计划中被选中；仅 `SearchTests` 一个在线模型方法为有意的方法级排除。`UITests` 的 `selectedTests` 为空表示不限定，不是排除 | `ios/TestPlans/*.xctestplan` | [07](07-TESTING-AND-COVERAGE.md) |
| TEST-03 | P2 | 源码确认 | 大量 XCTest 使用固定预算轮询，超时后只表现为条件仍为真，诊断弱 | `Storage/PagedOpening.swift:141,148`，`ios/MilesWriteTests/` | [07](07-TESTING-AND-COVERAGE.md) |
| TEST-04 | P3 | 源码与 git 确认 | 提交 `4353f597` 删除 3 个 Python 守卫测试（341 行）及被守卫的生产代码；不构成削弱断言，但断言总数不能只看 diff 行数 | `ios/ci/test_paged_*.py`（已删除） | [07](07-TESTING-AND-COVERAGE.md) |
| TEST-05 | P2 | 源码确认（轻度） | 存在仅为测试而存在的生产钩子 | `evidence/test.md` | [07](07-TESTING-AND-COVERAGE.md) |
| TEST-06 | P2 | 源码确认 | 源码字符串匹配测试与行为测试混在一起，前者不能证明行为 | `evidence/test.md` | [07](07-TESTING-AND-COVERAGE.md) |
| TEST-09 | P3 | 源码确认 | 3 个 XCTSkip 均为环境门禁；`SIMULATOR_UDID` 缺失时会跳过 | `evidence/test.md` | [07](07-TESTING-AND-COVERAGE.md) |
| TEST-10 | P2（由 P1 下调） | 按作业复核 | 可读取首个断言或编译错误，原流程缺少摘要，#444 已补充 | `evidence/test.md`，`evidence/ci.md` | [07](07-TESTING-AND-COVERAGE.md) |
| TEST-11 | P2 | 源码确认 | 测试与改动的映射（`pr_tests.py`）依赖人工登记 | `ios/ci/pr_tests.py` | [07](07-TESTING-AND-COVERAGE.md) |

## CI、Mac Runner 与合并治理

| 编号 | 严重度 | 证据状态 | 摘要 | 主要位置 | 详细 |
|---|---|---|---|---|---|
| CI-01 | P1 | 源码与测试断言确认；未复现漏测 | 快速通道需按文件收窄：部分原生测试驱动与 CI 判定脚本（`ios/ci/test.sh`、`parallel_gate.py`、`pr_tests.py`、`cached_xcodebuild.py`、`native_slot.py`、`recheck*.py`、`.github/workflows/ios.yml` 等 `ios-*.yml`、`tools/ci/auto_batch.py`、`pr_scope.py` 等）被判为 `maintenance_only`，只跑 Python 单测，不跑 XCTest，且可被自动合并。`ios/ci/package.sh` 被明确排除（`test_pr_scope.py:126-133`）；`test_shards.py`、`test_main_simulator.py`、`offline_gate.py`、`ui_split.py`、`full-test-evidence.py`、`main-test-proof.sh` 也不在快速通道内 | `tools/ci/pr_scope.py`，`tools/ci/test_pr_scope.py:118-133` | [08](08-CI-CD-AND-RUNNERS.md) |
| CI-02 | — | **已撤回**（编号保留） | 批次判定已通过 `test.sh` 调用 `offline_gate.py`/`parallel_gate.py` 校验精确期望集合与计数；`pr_tests.py --verify` 校验变更套件/方法；`auto_batch.py` 运行 `test.sh full` 并检查 `full-test-evidence`。`record-batch` 警告只影响回执生成，主线无有效回执时独立重跑全量。未确认新缺口，不建议重新实现已有保护 | `ios/ci/test.sh`，`ios/ci/offline_gate.py`，`ios/ci/parallel_gate.py`，`ios/ci/pr_tests.py`，`tools/ci/auto_batch.py` | [08](08-CI-CD-AND-RUNNERS.md) |
| CI-03 | P1 | **实测**（口径：「Goodnotebility iOS / simulator」，n=158，2026-12-19 后，已用原脚本复现）；根因为待核对假设 | 主工作流模拟器排队 P50 5 秒、P90 86 分钟、P95 117 分钟；执行 P50 14.2 分钟。全部自托管模拟器作业合并口径排队 P90 约 20 分钟（n=426）。所有标签共享同一台 Apple Silicon Mac，`miles-ci` 约 13% 占用不能单独证明整机容量；排队数据不能单独证明根因，需 T4-8 准入日志核对 | `evidence/ci.md` §2.2，`docs/macos-runner.md` | [08](08-CI-CD-AND-RUNNERS.md) |
| CI-04 | P2（由 P1 下调） | 实测（58 份失败日志） | 失败日志中 31 份为功能断言，14 份为界面准备问题，其余待分类 | `evidence/ci.md` §失败分类 | [08](08-CI-CD-AND-RUNNERS.md) |
| CI-05 | P1（历史迁移问题；残留登记需清理） | 实测（694 个作业复算） | 迁移前窗口（2026-12-13 至 12-19）的 694 个作业在名称为「GitHub Actions」的托管 runner 上执行（430 个 `ubuntu-24.04`，254 个带 `xcode-27` 标签，10 个 `ubuntu-latest`），与文档「所有任务在专用 Mac 上执行」不符。迁移后 `runs-on` 已改为自托管标签。`xcode-27` 是否为托管 macOS 镜像标签需核对。另有旧分支仍登记 13 个工作流（含带 `contents: write` 的发布工作流），其登记状态待核实 | `evidence/ci.md` §0 第 6 条 | [08](08-CI-CD-AND-RUNNERS.md) |
| CI-06 | P1 | 设置与源码确认；残余风险 | 公开仓库上的自托管 Mac：fork 审批、`pull_request` 来源条件、零仓库 secret 均到位；残余风险是任何写权限者或旧分支 push 都能在 Mac 上执行代码 | `.github/workflows/` | [08](08-CI-CD-AND-RUNNERS.md) |
| CI-07 | P1 | 设置与服务配置摘要确认（已修正表述并脱敏） | 合并闸门为：`main` 有 ruleset 要求「简体中文说明检查」一项；**无人工审批要求**。仓库外的定时服务每 20 秒运行 `auto_merge.py`，使用所有者的凭据（权限偏大，覆盖写入与工作流操作） | GitHub ruleset；脱敏后的仓库外服务配置摘要 | [08](08-CI-CD-AND-RUNNERS.md) |
| CI-08 | P2 | 度量 | CI 控制面约 1.78 万行（YAML 约 2,255、Python 约 14,782、Shell 约 758），相当于原生产品 Swift（63,303 行）的约 28%；`MILES_*` 变量在 CI 代码中出现约 40 次，选测至少四套实现 | `tools/ci/`，`ios/ci/` | [08](08-CI-CD-AND-RUNNERS.md) |
| CI-09 | P2 | 实测 | 自动批量协调器本身不稳定 | `evidence/ci.md` | [08](08-CI-CD-AND-RUNNERS.md) |
| CI-10 | P2 | 实测 | 失败与取消的作业占用大量 runner 时间（2026-12-19 后 iOS 运行：196 成功、40 取消、36 失败） | `evidence/ci.md` | [08](08-CI-CD-AND-RUNNERS.md) |
| CI-11 | P2 | 登记已核对 | 28 项登记中 13 项不在主线，主线 15 项中尚无确证可删除配置 | `evidence/ci.md` | [08](08-CI-CD-AND-RUNNERS.md) |
| CI-12 | P3 | 源码确认 | 规则在根 `AGENTS.md`、`docs/`、局部规则中重复，措辞已有差异 | `AGENTS.md`，`docs/macos-runner.md` | [09](09-REPOSITORY-AND-AGENTS.md) |
| CI-13 | P2 | 原疑虑已排除 | 未命中回执仍完整回归。独立回执读取期间的重跑竞态见 #455 | `tools/ci/` | [08](08-CI-CD-AND-RUNNERS.md) |

## 服务端、仓库与代码质量

| 编号 | 严重度 | 证据状态 | 摘要 | 主要位置 | 详细 |
|---|---|---|---|---|---|
| SRV-01 | P1（隐私与合规） | 源码与合规文档确认 | 删除 Google 账户只清理本地会话、票据和授权记录，全仓库无 Google revoke 调用；合规文档要求说明上游撤销。Apple 路径已有持久化撤销重试队列，不在此列 | `server/google.mjs`（`completeDelete`），`docs/ios-release-compliance.md:16` | [05](05-DATA-INTEGRITY-AND-PRIVACY.md) |
| REPO-01 | P2 | 实测 | 近 60 天 701 个非合并提交中 250 个修改了 `ios/CHANGELOG.md`，与 `docs/changelog.md` 和 `AGENTS.md` 的「普通 PR 不改集中日志」规则相矛盾 | `ios/CHANGELOG.md`，`docs/changelog.md` | [09](09-REPOSITORY-AND-AGENTS.md) |
| CODE-01 | P2 | 度量 | 巨型文件：`AssistantPanel.swift` 2,191 行，其后依次为 `CloudAccount.swift` 1,338、`TutorMistakes.swift` 1,286、`MathGraph.swift` 1,124 | `ios/MilesWrite/` | [06](06-CODE-QUALITY.md) |
| CODE-02 | P2 | 度量 | `Assistant/` 目录 43 个文件，是最大的子系统，职责多、状态跨文件 | `ios/MilesWrite/Assistant/` | [06](06-CODE-QUALITY.md) |
| CODE-03 | P2 | 源码确认 | 业务逻辑依赖本地化字符串（与 UX-05 同源），改文案即改行为 | `Assistant/AssistantTools.swift:676-686` | [06](06-CODE-QUALITY.md) |
| CODE-04 | P3 | 源码确认（grep 计数） | 偏好键重复声明：全仓库 88 处 `@AppStorage` 字面量声明、39 个键；`localOCR`、`lowPower` 各在 10 个文件中声明，同一键的变量名也不统一（如 `ink`、`recognition`）。当前默认值一致（均为 `false`），但有漂移风险 | `App/WritingDesk.swift:41-43`，`App/StudyAccess.swift:397`，`Settings/SettingsScreen.swift:94-99`，`Ink/InkRecognition.swift:13`，`Settings/PerformanceDiagnostics.swift:11` | [06](06-CODE-QUALITY.md)，[03](03-UI-UX-AUDIT.md) |
| CODE-05 | P3 | 源码确认（风险低） | 实验代码随发布构建编译：`NotebookChunkLab` 的 actor 在发布构建中仍被编译，运行时由 `enabled = false` 关闭；`shadowEnabled` 仅在 DEBUG 中定义，调用处也在 DEBUG 块内，因此编译正确 | `Storage/NotebookChunkLab.swift:9-17`，`App/DeskLifecycle.swift:72-78` | [06](06-CODE-QUALITY.md) |
| CODE-06 | P3 | 源码确认（疑似失效） | 失效词条：`FilePanel.xcstrings:361` 有「导入本机文件」词条，Swift 源码中无该键引用，该字样只出现在教程文本中（`Settings/SettingsTutorial.swift:67`）。删除前需再做一次全仓库引用检查 | `ios/MilesWrite/FilePanel.xcstrings:361`，`Settings/SettingsTutorial.swift:67` | [06](06-CODE-QUALITY.md) |
| CODE-07 | P2 | 源码确认（主审已复核） | 重复入口的代码侧汇总：文字两套编辑器（UX-08）、页面缩略图双按钮（UX-02）、整本 PDF 分享双入口；题目本与错题本共享存储但筛选、复习行为与内容范围不同，不是单纯重复（UX-09）；备份入口分散于三处以上（UX-04）。底层数据并非重复，属界面层重复 | `Canvas/DeskActions.swift:95-104`，`Assistant/QuestionBoard.swift`，`Assistant/TutorMistakes.swift`，`Documents/FilePanel.swift` | [06](06-CODE-QUALITY.md)，[03](03-UI-UX-AUDIT.md) |
