# 13 · 审计覆盖范围、局限与修正记录（iOS）

基线：`main@2e6f564fce4ed88f3f224c7fcbb8cf37a3b333b2`（2026-12-23 07:37 +08）。审计日期：2026-12-23。范围：iOS 原生应用（`ios/`）及其 CI、测试与文档。网页端按用户指示未纳入。

## 〇、阅读须知

- 本轮**没有运行任何构建、测试、模拟器、界面测试或工作流，也没有任何性能实测数据**。结论来自静态源码阅读、GitHub 只读 API 和历史数据。
- 任务书要求的 15 个必审学生场景中，有几项只完成了源码路径追踪，没有设备验证；未完成的部分在第二节列出。
- 第四节记录了审计过程中对早期结论的撤回、降级和更正。阅读时以修正后的结论为准。
- 本报告没有把“未检查”写成“不存在问题”。凡未检查的范围，都在本章明确列出。

## 一、覆盖矩阵

### 1.1 按审计线

| 审计线 | 报告 | 证据笔记 | 方法 | 完成情况 |
|---|---|---|---|---|
| 架构与模块 | [01](01-PRODUCT-AND-ARCHITECTURE.md) | `evidence/data.md`、`evidence/perf.md` | 源码阅读；目录统计 | 完成。架构文档只抽查路径，未逐条核对 |
| 性能与能耗 | [02](02-PERFORMANCE-AND-ENERGY.md) | `evidence/perf.md` | 源码阅读；未测量 | 完成（源码确认，无实测） |
| UI 与产品逻辑 | [03](03-UI-UX-AUDIT.md) | `evidence/ux.md` | 源码阅读；未截图、未真机、未用 VoiceOver | 完成。UX-08、UX-09 已由主审独立复核并修正范围与语义 |
| 学生流程 | [04](04-STUDENT-USER-JOURNEYS.md) | `evidence/flow.md`、`evidence/ai.md` | 源码路径追踪 | 部分完成（见第二节） |
| 数据与隐私 | [05](05-DATA-INTEGRITY-AND-PRIVACY.md) | `evidence/data.md`、`evidence/ai.md` | 写入路径、CAS、同步守卫、外发清单 | 完成主要路径；部分路径未核对（见 1.4） |
| 代码质量 | [06](06-CODE-QUALITY.md) | 无单独笔记 | 统计、grep、结构近似重复脚本 | 完成。语义重复未覆盖 |
| 测试体系 | [07](07-TESTING-AND-COVERAGE.md) | `evidence/test.md` | 静态统计、测试计划结构、覆盖矩阵 | 完成。**未运行任何测试** |
| CI 与 Runner | [08](08-CI-CD-AND-RUNNERS.md) | `evidence/ci.md`，本地原始数据 | GitHub 只读 API，运行与作业数据 | 完成。时间窗口有限（见第五节） |
| 仓库与 Agent | [09](09-REPOSITORY-AND-AGENTS.md) | 无单独笔记 | 规则文件阅读、字节统计 | 完成。Skill 内容未逐个核对 |
| 重构方案 | [10](10-REFACTORING-PROPOSAL.md) | 无 | 基于 01–09 | 完成。收益均待测 |
| 实施路线 | [11](11-IMPLEMENTATION-ROADMAP.md) | 无 | 基于 12 | 完成。是建议，不是实施许可 |
| 发现登记 | [12](12-FINDINGS-REGISTER.md) | 无 | 汇总与复核 | 完成。102 个编号 |

证据笔记共 7 份，位于 `evidence/`：`data.md`、`perf.md`、`ux.md`、`flow.md`、`ai.md`、`test.md`、`ci.md`。网页线的笔记 `web.md` 不在本报告的证据目录中，它的内容已按用户指示排除。

### 1.2 按源码目录

下表中的文件数来自 `ios/MilesWrite/` 下的 Swift 文件统计。“深入”指读完了关键调用链；“抽查”指只读了部分入口；“未核对”指本轮没有追踪。

| 目录 | Swift 文件 | 深度 | 说明 |
|---|---|---|---|
| `Assistant/` | 43 | 深入：请求授权、撤销凭据、题目本删除。抽查：`AssistantService`、`TutorDelivery` | 助教写回的撤销入口见 AI-01 |
| `Canvas/` | 29 | 深入：`CanvasSaving`、`CanvasViewport`、`CanvasDocuments`、`CanvasPages`、`CanvasEditing`。抽查：`CanvasTextEditing`、`CanvasLasso`、`CanvasHistory` | 保存触发见 PERF-01、PERF-06 |
| `Sync/` | 25 | 深入：代数守卫、合并前复查。未核对：`CloudDrive`、`CloudMerge` 的完整链路 | 账户删除见 SRV-01 |
| `App/` | 22 | 深入：`WritingDesk` 生命周期、`DeskPresentation`。抽查：`HomeView`、`PersonalShelf`、`StudyAccess` | |
| `Storage/` | 20 | 深入：`BoardStore`、`BoardArchive`、`Board`、`Library` 索引。抽查：`RecordingSession`、`NotebookBackup`、`PagedOpeningLoader`。未核对：`LibraryHistory`、`BoardRecovery` 完整恢复路径 | |
| `Ink/` | 18 | 抽查：`PencilTrace`、`StrokeAssist`、`InkRecognition`。未深入：`MathGraph`、`GraphStudio`、`GraphTools`（合计 2641 行） | |
| `Documents/` | 17 | 抽查：`DocsRender` 批注变换、`DocsImport` 旋转、`DeskImport`、`FilePanel` | 旋转页见 FLOW-01 |
| `Search/` | 16 | 抽查：`SearchIndex`、`SearchModel`。OCR 线程模型未核对 | 搜索 Issue 见第二节 |
| `Settings/` | 8 | 深入：`SettingsScreen` 偏好声明、`SettingsTutorial`。抽查：`PerformanceDiagnostics` | |
| `Journal/` | 3 | 未核对 | |
| `NoteOCR/` | — | 第三方 vendored `sherpa-onnx`（2726 行），未审计 | 属于第三方代码 |
| `StudyWidget/` | — | 存在，未审计 | |
| `ios/ci/`、`tools/ci/`、`.github/workflows/`、`ios/TestPlans/` | — | 深入（CI 脚本、工作流结构、测试计划） | 见 07、08 章 |
| `ios/MilesWriteTests/`、`ios/MilesWriteUITests/` | — | 统计与抽查：625 个测试方法，UI 测试 13 个文件 | 未运行 |

### 1.3 任务书 §四的对照

| 任务书条目 | 完成情况 | 未完成或未覆盖的部分 |
|---|---|---|
| 4.1 架构与工程设计 | 主要部分完成 | 多窗口并发（05 章 §五）；循环依赖（未做依赖图分析）；历史兼容层（未系统核对）；第三方依赖的必要性（未核对） |
| 4.2 性能与资源消耗 | 源码路径完成；无实测 | 搜索、OCR 与本地模型的运行时成本未列为发现；内存增长与泄漏、GPU 与网络开销未测；真机的 Pencil 延迟、120 Hz、压感未测 |
| 4.3 UI、UX 与产品逻辑 | 入口清单与重复分类完成（03 章） | 未截图、未真机；横竖屏、分屏、窄窗口只做了有限覆盖（UX-16）；视觉一致性（间距、字号、动效）未逐项核对；无障碍只做了部分（F09 部分改善，需 VoiceOver 实测） |
| 4.4 完整学生使用场景 | 16 行矩阵（见 04 章），其中 15 项对应任务书，外加 1 项补充 | 见第二节 |
| 4.5 数据安全与隐私 | 写入路径、CAS、恢复、同步守卫、外发清单完成 | 游客数据复制；断网、重试与重复请求的完整路径；退出登录后的异步任务收尾；多窗口同时编辑；iCloud 与 Drive 的完整链路 |
| 4.6 代码质量与 AI 遗留 | 规模统计、变更统计、结构近似重复完成 | 死代码未做工具扫描；未使用依赖未检查；语义重复未人工审查；“注释描述的保护措施是否生效”只抽查了存储与同步 |
| 4.7 测试体系 | 静态统计、计划结构、覆盖矩阵完成；未运行测试 | 测试的实际通过状态未知；性能测试不存在；端到端测试只做了结构判断 |
| 4.8 GitHub Actions 与 Runner | 数据、配置、安全控制完成；未触发、未重跑 | 准入锁的实现未核对（CI-03 根因为待核对假设，见 T4-8）；所有标签共享同一台 Mac，单个标签占用率不能单独证明整机算力或根因；编译缓存与产物复用未系统核对；批次命中率不可测（产物保留期短） |
| 4.9 仓库与 Agent 协作 | 规则文件结构、接手成本、规则重复完成 | Skill 的内容未逐个核对；隐藏目录与资源目录未逐项审计 |

### 1.4 未覆盖的模块与路径（明确列出）

以下内容本轮**没有检查**，不能据此认为它们没有问题：

- `LibraryHistory`、`BoardRecovery` 的完整恢复路径（只核对了写入安全）；
- `NotebookChangeSet` 的完整语义（只作为作用域类型被引用）；
- `Journal/` 的三个文件；
- Drive 与 iCloud 的完整链路（增量批次、游标、冲突解决）；
- `shared/` 协议与 Swift 解码的字段一致性；
- 游客数据复制；
- 多窗口同时编辑的并发行为；
- 断网、重试与重复请求的完整路径；
- 用户退出登录后异步任务的收尾；
- `Ink/Graph*`、`MathGraph`、`GraphStudio`、`GraphTools`（合计 2641 行）的算法与依赖；
- `NoteOCR/` 的第三方代码；
- `StudyWidget/`；
- 未使用的依赖与未使用的资源；
- 隐私清单与 App Store 隐私标签的声明（本轮未检查）；
- 两种语言的本地化完整性（只抽查了 UX-07、CODE-06 相关词条）；
- 编译缓存与构建产物复用；
- 原生准入锁的实现（CI-03）；
- 旧分支上的 13 个工作流的内容（只统计了登记，未逐个核对）；
- 服务端：除 Apple 撤销队列、Google 删除路径、`ask` 路由日志外，没有审计。

## 二、学生场景与历史 Issue 复核

### 2.1 任务书要求的场景

任务书 §4.4 列出的 15 个场景，在 [04 章 §二](04-STUDENT-USER-JOURNEYS.md) 的矩阵中逐项标注了状态。状态定义同样在 04 章。此处只列出结论性的事实：

- 16 行矩阵中，**有缺口**的 15 行（其中 1 行属于产品决策）；**源码路径完整**的 1 行（第 13 行，仍需设备验证）；**未核对**的 0 行。
- 补充的 7 个场景（S17–S23）全部标为有缺口或待验证。
- 原先未核对的 6 项（第 2、5、6、9、10、14 项）已完成补充源码追踪，结论已并入 04 章 §二。追踪为源码推演，**未经设备验证**；其中第 2、6、14 项为「源码路径完整，有缺口」，其余为「有缺口」。

### 2.2 历史 Issue 复核

| Issue | 本轮结论 | 对应编号 |
|---|---|---|
| #325 连续 PDF 翻页的保存 | **成立**（源码确认）。数据线曾判定“已被反证”，该判定已撤回。范围为连续 PDF 的 `trackPDFPage`、页码与页面导航；普通 pen/marker 笔画在 `mayAppend` 时走增量，不属于此项 | PERF-06 |
| #355 助教首问失败后重试 | 源码推演成立；未逐行复核 | AI-05 |
| #357 题卡回到原题（分页页序） | 源码推演成立：手绘圈选的题目以世界坐标回原题，分页重排后可能落到其他页；PDF 锚点不受影响。未设备复现 | FLOW-12 |
| #359 切本时录音错误丢失 | 机制确认；草稿未丢失。对象上限门禁已修复，残留为非容量原因失败时的切本 | FLOW-04、DATA-01 |
| #369 范围外笔记识别完成时清空结果 | 源码复核：范围外路径不成立（已撤回）；「所有画板」范围下的同类清空仍存在 | AI-06（撤回）、AI-13 |
| #378 插页位置跟随当前页 | 工具栏路径已修复；无 picker 的路径残留 | FLOW-06、DATA-03 |
| #379 返回书架后的迟到分享面板 | 主线已有守卫，大概率已修复，待实测 | — |
| #380 纹理重选在备用页产生空白页 | 未核对 | — |
| #381 “知道了”撤销教程入口 | 确认 | FLOW-05 |
| #390 关闭手写搜索后自动索引仍识别 | 收窄：仅已开始的当前行仍会完成识别，后续行在取消检查处停止 | AI-07 |
| #397 文字框编辑后返回搜索结果 | 源码推演（条件性）：命中点位置变化后恢复定位失效；未设备复现 | AI-08 |
| #399 返回书架后朗读未结束 | 未复核源码；按 Issue 登记 | AI-09 |

## 三、历史审计逐项复核

对象：`docs/product/UX_AUDIT.md`（基线 `5e174db`）。历史 UX 审计共 24 项（F01–F24）。下表以逐项表格为准，不采用 UX 线摘要中的计数。

| 编号 | 历史问题（摘要） | 本轮结论 | 当前证据 | 对应编号 |
|---|---|---|---|---|
| F01 | 助教预告与实际发送不同源 | 部分修复：`TutorSendPlan`、`plan.isBlocked` 已统一预告与发送判断；运行时与授权范围需 05 章验证 | `TutorDelivery.swift:140`，`AssistantPanel.swift:712,1186,1212` | — |
| F02 | 按页导入被忙状态阻塞，需重选文件 | **未复核** | `DeskImport.swift:270-276` 有 offer 保留逻辑，未完整验证 | — |
| F03 | 保留整份需两次确认 | **仍成立** | `App/DeskPresentation.swift:189`，`Documents/DeskImport.swift:284-289` | UX-14 |
| F04 | 保存失败文案笼统 | **已修复** | `Canvas/CanvasSaving.swift:68-96`（space、access、conflict、other 四类） | — |
| F05 | 录音中打开题目本强制结束录音 | **仍成立** | `Canvas/DeskNavigation.swift:135-146`，`App/DeskPresentation.swift:183` | UX-01 |
| F06 | 未选对象时双指缩放纸面 | **未复核**（图片保护存在，其他对象类型需真机） | `Canvas/CanvasController.swift` 未复核 | — |
| F07 | 两个“空白页”入口不一致 | **仍成立** | `NoteControls.swift:49-67` | UX-02 |
| F08 | 画布文字与菜单文字两套编辑器 | **仍成立** | `Canvas/DeskActions.swift:95-104` | UX-08 |
| F09 | VoiceOver 读参考讲义正文 | **部分改善**：阅读模式可读取文字块与 PDF 文字层，但默认是图片模式，VoiceOver 只读到「只读快照」标签；阅读模式不含手写笔迹。需 VoiceOver 实测 | `App/NotebookReference.swift:224,251,440-471` | FLOW-11 |
| F10 | 误移除笔记后找回困难 | **大体已改善**（“最近移除”入口在书架） | `App/PersonalShelf.swift:83-99,142,254` | — |
| F11 | 助教“更多”菜单过长 | **仍成立**（约 10 项，另有回答菜单 7 项以上） | `Assistant/AssistantPanel.swift:791-820,1037-1110` | UX-15 |
| F12 | 自定义 AI 是否可回答、可否联网 | **部分改善**（#419 加入空回答提示；其余未复核） | 提交 `6988564e` | — |
| F13 | 搜索无结果与仍在索引的区分 | **部分改善**：`SearchRecognitionCoverage` 区分「待识别」「已暂停」「手写或图片识别未开启」等情况；但「全部来源」且手写与图片均未开启时，无结果页不说明未搜索手写内容 | `Search/SearchView.swift:31-44,244-246,303-308` | AI-12 |
| F14 | 交作业或备份可编辑数据的选择 | **部分改善**（分享整本 PDF 与保存备份已分开，但出现重复与命名分散） | `Documents/FilePanel.swift:103,197` | UX-03、UX-04 |
| F15 | iCloud 恢复列表断网后刷新 | **未复核** | `ICloudBackupPanel.swift` 有 4 处刷新或重试，断网路径未验证 | — |
| F16 | 设置只露出当下要调的内容 | **仍成立**（8 页、约 25 个控件；性能页暴露诊断） | `Settings/SettingsScreen.swift:20,391-460` | UX-10、UX-11 |
| F17 | 撤销有效状态 | **未复核** | — | — |
| F18 | 先写一笔而不是先完成教程 | **大体已改善**（非阻塞卡片，教程按需打开；但教程指令不准） | `Settings/SettingsTutorial.swift:140,149-177` | UX-07 |
| F19 | 系统搜索点击命中打开本或页 | **未复核** | — | — |
| F20 | 题目本快速找复习任务 | **仍成立**（题目本与错题本并存，但两者内容范围、筛选与复习行为不同，不是单纯重复；快速筛选未复核） | `Assistant/AssistantPanel.swift:815` | UX-09 |
| F21 | 本机保存、云备份、同步状态说清 | **部分改善**（`DeskSavedFeedback` 含 drive 状态；云端语义未全面复核） | `Canvas/DeskStatus.swift:135` | — |
| F22 | 助教收起后硬件键盘仍可用 | **已修复** | `DeskTutor.swift:22`，`DeskToolbar.swift:215` | — |
| F23 | 录音的键盘、Pencil、VoiceOver 混用 | **部分改善**（accessibilityActions 已接入；真机未验） | `Storage/RecordingPanel.swift:507` | — |
| F24 | 历史版本占空间 | **未复核** | — | — |

**统计（按上表逐项计）**：已修复 2 项（F04、F22）；部分修复或改善 9 项（F01、F09、F10、F12、F13、F14、F18、F21、F23）；仍成立 7 项（F03、F05、F07、F08、F11、F16、F20）；未复核 6 项（F02、F06、F15、F17、F19、F24）。F09、F13 为补充源码追踪后由未复核改为部分改善。

UX 线的笔记中有两处摘要计数，互相不一致，且都与其自身的逐项表格不一致：一处写作“已修复约 4 项、部分改善约 6 项、仍成立约 6 项”（见 03 章 §六），另一处写作“已修复 3 项、大体改善或部分改善 6 项、仍成立 6 项、未复核 9 项”。以本表的逐项结论为准。

另外，`docs/product/USER_JOURNEYS.md` 中的 J01–J24 只对与学生主线相关的几条给出了判断（见 04 章 §六）；其余未逐条复核。

## 四、主审修正记录

以下是审计过程中被修正的结论。每一项都保留了初稿结论与修正后的结论，便于复核。

| # | 对象 | 初稿结论 | 修正后结论 | 依据 |
|---|---|---|---|---|
| 1 | #325 与 PERF-06 | 数据线判定 #325 已被反证（DATA-02） | **撤回**。#325 成立，PERF-06（P2）。反证检查的是 `publishPage`，没有覆盖 `trackPDFPage()` → `changed()` 的真实保存路径。主审此前对用户的口头表述（“#325 不成立”）同样错误，已在对话中更正 | `Canvas/CanvasViewport.swift:225-229`，`Canvas/CanvasDocuments.swift:6-12`，`Canvas/CanvasSaving.swift:104-116` |
| 2 | AI-04（第三方中转未点名） | 判定为问题 | **撤回**。网页端隐私政策已点名该中转方；iOS 端披露是否充分转为合规判断（决策 D12），不作缺陷结论 | `TutorDisclosure.message`；网页隐私政策 |
| 3 | AI-02（题目本删除） | P2 | **P3**。确认文案已写“题目和复习记录将被移除”，缺的只是“不可恢复”；`QuestionLedger.remove` 保留 source receipt 是有意设计 | `Assistant/TutorMistakes.swift:1185-1189`，`Assistant/QuestionLedger.swift:425-440` |
| 4 | AI-10（名称建议空上下文） | P2 | **P3**。作者自判不构成缺陷，P2 标注与其矛盾 | `Canvas/DeskTutor.swift:121-124` |
| 5 | AI-01（助教撤销入口） | 撤销凭据存在视图状态中 | 保留 P2，补充核对结果：写回经 `installPages` 注册系统撤销，**写入本身仍可撤销**；问题是入口不可靠，不是不可撤销 | `Canvas/CanvasPages.swift:251-254`，`Canvas/CanvasEditing.swift:149-171` |
| 6 | FLOW-01（旋转页导出） | “忽略页面旋转”，P1 | **P2，理论风险**。`pageSize` 已按 `/Rotate` 交换宽高；只有渲染变换是否叠加旋转未证实，需渲染验证 | `Documents/DocsImport.swift:411-413`，`Documents/DocsRender.swift:514-520` |
| 7 | UX-06（首页手势） | “代码里没有长按笔尾手势” | **不成立**。停笔后的 hold 提示与确认存在；只是文案“长按笔尾”描述有误，P3 | `Ink/StrokeAssist.swift`，`App/HomeCopy.swift:40` |
| 8 | TEST-02（IntegrationTests 排除） | P1，“大面积隐形排除” | **P3**。脚本计数的 24 是条目数，含方法级排除；顶层类为 15 个，全部在其他计划中被选中；唯一的方法级有意排除是在线模型测试。`UITests` 的 `selectedTests` 为空表示不限定，不是排除 | `ios/TestPlans/*.xctestplan` |
| 9 | TEST-04（测试删除） | 被删测试约 53 行 | **约 340 行**（3 个 Python 守卫测试）；同时删除了被守卫的生产代码。不构成削弱断言，但说明大型拆分的断言总数不能只看 diff 行数 | 提交 `4353f597` |
| 10 | TEST-10（iOS 失败原因） | P1，界面准备失败为主 | **P2，证据不足**。近三次失败的日志没有可用断言信息，无法区分产品失败与界面准备失败 | `gh run view --log-failed` 输出 |
| 11 | CI-03（模拟器排队） | P90 86 分钟（口径不清） | **口径限定**。86 分钟仅适用于主 iOS 工作流（n=158，2026-12-19 之后）。全部自托管模拟器作业的排队 P90 约 20 分钟（主审复算，n=426）。两个数字都要保留。占用率与排队数据不能单独证明整机容量或根因（见第 48 项） | `notes/ci-data/` 原始数据 |
| 12 | CI-05（694 个托管作业） | 与文档不符，P1 | **迁移前历史问题**。694 个作业在 2026-12-13 至 12-19 之间运行于托管 runner，迁移后 `runs-on` 已改为自托管标签。残留问题是旧分支上仍登记 13 个工作流。`xcode-27` 标签的来源未核实 | `notes/ci-data/` 原始数据 |
| 13 | CI-07（合并闸门） | 初稿称“main 无分支保护” | **更正**：main 有 ruleset，唯一必需检查为“简体中文说明检查”，**没有人工审批要求**。服务器上的 systemd 定时器以所有者凭据运行自动合并脚本 | GitHub ruleset（只读查询）；服务单元 |
| 14 | CI-04（失败分类） | P1 | **P2**。58 份失败日志中，31 份为功能断言，14 份为界面准备问题，其余 13 份未分类；近期日志不可用，无法用于判断 | `notes/ci-data/logs/` |
| 15 | PERF-03（同步保存屏障） | P1 | **P2，有意设计**。切本与离开画板等需要成功与否否决权的路径仍使用同步 `save()`（`writer.sync`），作为数据安全屏障；`WritingDesk` 非活跃阶段调用 `saveForInactivity()`，它在后台任务可用时请求 `beginBackgroundTask` 并异步 `writeSnapshot`，后台令牌不可用时回退到同步 `save()`。保留同步屏障，只减少屏障内的工作量；不得把全部后台保存说成同步（见第 45 项） | `Canvas/CanvasSaving.swift:312-366`，`App/WritingDesk.swift:148` |
| 16 | PERF-02（内联 PDF） | 默认内联会放大写入 | 机制确认，成本未测，保持 P1，待产品决策（D2） | `Settings/SettingsScreen.swift:96`，`Storage/BoardArchive.swift:160-170` |
| 17 | CODE-05（实验代码） | 发布版含实验代码 | **风险低**。该代码在发布构建中编译，但运行时关闭；`shadowEnabled` 与调用处都在 DEBUG 中，编译正确 | `Storage/NotebookChunkLab.swift:9-17` |
| 18 | 02 章：热状态降级 | “未见热状态降级” | **更正**。`LocalWorkScheduler` 对本地后台工作有热状态与低电量门控；但不覆盖编辑器的保存路径 | `App/LocalWorkScheduler.swift:41-51,93-123` |
| 19 | 02 章：超限合并 | “超限合并为完整检查点” | **更正**。`cumulativeSuffix` 在超过 128 笔或校验失败时返回 nil，调用方随之做完整替换 | `Storage/Board.swift:70-84` |
| 20 | 05 章：撤销协调器 | 引用 `PagedUndoCoordinator` | **删除引用**。该文件已在提交 `4353f597` 中删除 | — |
| 21 | 05 章：DeskActions 路径 | `App/DeskActions` | **更正为** `Canvas/DeskActions`；DeskPresentation 的路径为 `App/` | — |
| 22 | 03 章：历史 UX 摘要 | 线摘要计数（3/6/6/9） | **以逐项表为准**（2/7/7/8），见第三节 | 见第三节 |
| 23 | 03 章：UX-12 的分类 | C 类（不得合并）与推荐合并并存 | **主审结论**：保留两种行为，共用一个入口（分段控件） | 03 章 §三（C 类说明）与 §四 UX-12 |
| 24 | 03、06 章：`AppStorage` 文件数 | 8 个文件 | **10 个文件**（grep 核对）；全仓库 88 处声明、39 个键。`evidence/ux.md` 的原文保留，作为原始记录 | `grep -rl` 结果 |
| 25 | 06 章：提交 `4353f597` | “删除了 570 行” | **改动 570 行（以删除为主）** | `git show --stat` |
| 26 | 07 章：`check-test-plans` | 作为合并门禁运行 | **更正**：在六个工作流中运行，但不是 `main` 的必需检查；它能否阻止合并未核实 | `checks.yml:82` 等 |
| 27 | 01 章：未核实的文档结论 | 对 `docs/architecture.md`、`docs/module-boundaries.md` 做了判断 | **删除**未核实的判断；MathGraph 三个文件合计 2641 行 | — |
| 28 | 登记表 | 只登记到 CODE-03 | **补登 CODE-04 至 CODE-07** | `12-FINDINGS-REGISTER.md` |
| 29 | 10 章：`TutorReceipt` 与 `CompoundEdit` | “TutorReceipt 对应一个或多个 CompoundEdit” | **更正**。`TutorReceipt` 是 before/after 快照；`CompoundEdit` 是画布内部另一套私有结构 | `Assistant/TutorDraft.swift:27-39`，`Canvas/CanvasEditing.swift:13` |
| 30 | 10 章：路线 A 中的 PERF-06 | 用 `viewportOnly` 处理页码 | **更正**。页码元数据能否轻量持久化需存储线确认，确认前不改保存路径 | — |
| 31 | 10 章：路线 C 的评估 | “经历过多次修复” | **删除**无依据的措辞；改为“近 90 天 `BoardStore` 有 44 次变更” | 02、07 章数据 |
| 32 | 11 章：AI-04 作为任务依据 | 列为待办 | **改为合规判断**（D12），并说明 AI-04 已撤回 | — |
| 33 | 04 章：场景编号 | “沿用任务书的 15 个场景” | **更正**：矩阵 16 行，第 13 行为补充项，任务书第 13–15 项对应第 14–16 行 | — |
| 34 | 登记表与 03 章：文字 | 未更正 | 主审已独立复核 UX-08、UX-09：UX-08 仍为两套文字编辑器；UX-09 修正为题目本与错题本在筛选、复习行为与内容范围上不同，不是单纯重复（见第 46 项） | 03 章 §四、`evidence/ux.md` |
| 35 | #369 与 AI-06 | 登记为 Issue、未复现，P3 | **撤回**。`indexRevision` 对范围外笔记返回 nil，不触发重跑；同一范围内的同类清空另立 AI-13 | `Search/SearchView.swift:211-216,383-388` |
| 36 | PERF-12（打开路径的收据绑定） | P2，源码确认 | **撤回**。绑定只在未就绪时执行，此时写入受 `ready` 门控，队列为空，不阻塞主线程。此前的“打开时阻塞”判断不成立 | `Canvas/CanvasSaving.swift:51-54,106,313,355`，`Canvas/CanvasController.swift:507-510,523,542,651` |
| 37 | AI-07（#390） | 关闭手写搜索后，已入场的索引仍识别下一行 | **收窄**。仅已开始的当前行仍会完成；后续行在 `checkPower()` 的取消检查处停止 | `Search/SearchIndex.swift:769-770`，`Search/SearchModel.swift:30-36` |
| 38 | AI-08（#397） | 按 Issue 登记，未复现 | **改为源码推演（条件性）**：仅当命中点位置变化时恢复定位失效，结果列表仍在 | `Search/SearchView.swift:124-131,138-141` |
| 39 | PERF-01（完整检查点触发面） | 已列出的触发面 | **修正**：普通 pen/marker 笔画在 `CanvasInkInput.captureNativeChanges()` 中满足 `mayAppend`（使用中/结算中、pen 或 marker、笔数增加、不在撤销/重做）时传 `incremental: true`，不总是整本；橡皮与其他笔型、撤销/重做、工具与纸张切换、文字提交、页面操作、PDF 的 `trackPDFPage`/页码变化及默认 `changed()` 走完整检查点；`changed(navigation: true)` 因未传 `incremental` 仍会清空基线并走完整保存（见第 44 项） | `Canvas/CanvasInkInput.swift:369-390`，`Canvas/CanvasSaving.swift:104-122`，`Canvas/CanvasDocuments.swift:6-12,62`，`Canvas/CanvasReader.swift:109`，`Canvas/CanvasController.swift:865` |
| 40 | 候选：圈选收录的静默返回 | 初判为缺陷（静默返回） | **不成立，不立项**。「收进题目本」按钮在收录中已禁用（`Canvas/DeskControls.swift:303-306`）；其余静默分支多为短暂状态（未就绪、正在写入），且与「问助教」按钮同一写法 | `Canvas/DeskControls.swift:296-306`，`Assistant/DeskQuestions.swift:83-85` |
| 41 | 候选降级：AI-12、AI-13、FLOW-14 | 初判 P2 | **降为 P3**。AI-12 属于产品决策；AI-13 只在「所有画板」下出现，通常为短暂重跑；FLOW-14 的本机学习与本机模型入口已存在，只缺提示 | 对应条目 |
| 42 | CI-02（批次判定） | P1，认为批次只依据 xcresult 汇总、集合核验只是警告 | **撤回，编号保留**。`test.sh` 的自适应执行由 `parallel_gate.run → stage → validate_log → offline_gate.validate` 逐组核对，变更路径另跑 `pr_tests.py --verify`，全量路径另跑 `offline_gate.record`。串行路径由 `parallel_gate.py` 核验。双机交接还核对每片的分配、并集和计数；`offline_gate.validate()` 要求精确的排序清单与汇总计数，仅允许 `WIDGET` 跳过；`parallel_gate` 的 `__main__/run/validate_log` 校验精确选测与并集覆盖；`pr_tests.py --verify` 校验变更套件与方法；`auto_batch.py` 运行 `test.sh full` 并检查 `full-test-evidence`。`record-batch` 的警告只影响回执生成，主线没有有效回执时会独立重跑全量。未确认新的漏测缺口，不建议重新实现已有保护 | `ios/ci/test.sh`，`ios/ci/offline_gate.py`，`ios/ci/parallel_gate.py`，`ios/ci/pr_tests.py`，`tools/ci/auto_batch.py` |
| 43 | CI-01（快速通道） | 概括为“修改原生测试驱动会被判维护类”，并误列 `ios/ci/package.sh` | **按文件收窄**。许多 CI 脚本是有意走 `maintenance_only` 快速路径的；`ios/ci/package.sh` 被 `maintenance_only` 与 `test_pr_scope.py:126-133` 明确排除，`test_shards.py`、`test_main_simulator.py`、`offline_gate.py`、`ui_split.py`、`full-test-evidence.py`、`main-test-proof.sh` 也不在快速通道内。下列文件单改时原生规划和静态检查的区别见第 08 章，均不单独触发 XCTest。涉及 `ios/ci/test.sh`、`parallel_gate.py`、`pr_tests.py`、`cached_xcodebuild.py`、`native_slot.py`、`recheck*.py`、`.github/workflows/ios.yml` 等 `ios-*.yml`、`checks.yml`、`tools/ci/auto_batch.py`、`pr_scope.py` 等 | `tools/ci/pr_scope.py`，`tools/ci/test_pr_scope.py:118-133`，`tools/ci/auto_merge.py:coverage` |
| 44 | PERF-01（审计快照的触发分类，#439 后见实施表） | 写成普通笔画、擦除、工具、纸张、文字等默认全部整本保存 | **修正**。`CanvasInkInput.captureNativeChanges()` 中普通 pen/marker 在 `mayAppend` 为真（`usingTool \|\| settlingTool`、instrument 为 pen 或 marker、笔数增加、非撤销/重做）时传 `incremental: true`；`CanvasSaving.changed` 在 `!incremental \|\| isFocused` 时清空基线并走完整保存。`writeSnapshot` 仅在检查点年龄小于 300 秒且非 focused 时使用基线；`viewportOnly`/`mayAppend` 使用 `saveInkSuffix`。橡皮与其他笔型、撤销/重做、工具切换、纸张切换、PDF 的 `trackPDFPage`/页码变化（CanvasPages）、文字编辑、默认 `changed()` 走完整检查点。`changed(navigation: true)` 的调用点（`CanvasDocuments.swift:62`、`CanvasReader.swift:109`、`CanvasController.swift:865`）未传 `incremental`，仍清空基线并完整保存，只跳过返回历史失效。**#325 保留准确范围**（`trackPDFPage`、页码、文字、橡皮等），不扩大到普通 pen/marker 笔画 | `Canvas/CanvasInkInput.swift:369-390`，`Canvas/CanvasSaving.swift:104-122,184-255`，`Canvas/CanvasDocuments.swift:6-12,62`，`Canvas/CanvasReader.swift:109`，`Canvas/CanvasController.swift:865` |
| 45 | PERF-03 / DATA-06（后台保存） | 把切本、锁屏、进入后台都写成 `save()` 同步保存 | **区分**。`WritingDesk` 非活跃阶段调用 `saveForInactivity()`：它捕获变化、请求 `beginBackgroundTask("Save notebook")`，在串行写入队列上异步加速 `writeSnapshot`；后台令牌不可用时回退到同步 `save()`。同步 `save()`（`writer.sync`）仍用于需要成功否决权的切本/离开画板等路径，也作为后台回退。保留同步安全屏障，不把全部锁屏/后台保存说成同步，也不删除屏障 | `Canvas/CanvasSaving.swift:312-366`，`App/WritingDesk.swift:148`，`Canvas/DeskActions.swift:82`，`App/DeskLifecycle.swift:163` |
| 46 | 重复 UI 与 UX-09 语义 | 把所有相似入口归为重复；题目本与错题本被描述为同一数据的两套界面 | **逐项复核并修正**。“新建笔记本”（分页 `Board.notebook()`）与“新建无限白板”（无限 `Board()`）是不同画布类型，不是纯重复；“新建画板”快捷指令创建分页笔记本，“另建无限白板”创建无限白板。题目本（`QuestionBoard`，12 个筛选：全部/错题/待确认/待作答/学习中/已订正/已答对/已掌握/收藏/待复习/曾错过/待筛选，含题目网格、手写板、添加/编辑/搜索/知识点关联等）与错题本（`TutorMistakeBook`，按 `wasWrong \|\| isCard` 过滤，全部/待复习，复习流程与助教加入流程）共享存储与账本，但筛选、复习行为与内容范围不同；保留两者能力，只有在全部语义可保留时才考虑统一入口。其他候选：页面缩略图双按钮、整本 PDF 分享双入口为真重复；批注 PDF 分享重复仅条件成立；扫描/导入/页工具条为上下文入口；“移除笔迹”与键盘 Delete 目标不同；“返回题目本”未在当前界面找到；居中到第一笔仅在分页专注且宽度足够时条件重复 | `Canvas/NotePages.swift:14`，`App/HomeView.swift:12-17`，`App/PersonalShelf.swift:298-304`，`Canvas/NoteControls.swift:67`，`App/DeskSystemActions.swift:130-131`，`Assistant/QuestionBoard.swift:19-22`，`Assistant/TutorMistakes.swift:258-405`，`Documents/FilePanel.swift:103,170,249,254`，`Canvas/DeskControls.swift:247,335`，`Canvas/DeskToolbar.swift:257` |
| 47 | CI-08 规模统计 | 约 1.75 万行，并称超过全部 XCTest 2.2 万行 | **更正并中和比较**。当前工作树统计：YAML 约 2,255 行（工作流 2,213 + actions 42），Python 约 14,782 行（`tools/ci` 5,436 + `ios/ci` 9,346，86 个文件），Shell 约 758 行，合计约 17,795 行（约 1.78 万），约为产品 Swift（63,303 行）的 28.1%。不再声称超过 XCTest（测试 Swift 为 21,840 行、98 个文件） | 工作树 `git ls-files` 行数统计 |
| 48 | CI-03（占用率与排队推断） | 用 `miles-ci` 约 13% 占用推断“等待主要来自准入与串行约定，而不是机器不足” | **限定为假设**。按 `docs/macos-runner.md`，所有任务都在同一台 Apple Silicon Mac 上执行，标签是调度标签而非独立机器，同一 runner 可匹配多个标签；单个标签占用率不能独立证明整台 Mac 的剩余算力。排队时间统计本身也不能证明根因；P90 86 分钟仅适用于主工作流（n=158），合并口径约 20 分钟（n=426）。根因需 T4-8 读取 `native_slot.py` 准入日志与 `native-sample` 行核对 | `docs/macos-runner.md`，`notes/ci-data/` 原始数据 |
| 49 | 任务数量核对 | 00 章称 67 项任务（T5-8 已撤回） | **更正为 68 个编号任务、66 项有效任务**：P0 5 + P1 18 + P2 19 + P3 3 + P4 8 + P5 9 + P6 6 = 68；T5-8 与 T1-12 已撤回，编号保留。00、11、14 章统一说明，14 章列出全部编号任务及状态 | 11 章任务清单；12 章登记表 |
| 50 | D9 公开仓库安全细节 | 报告中的安全细节建议只保留在本地 | **采纳脱敏后纳入公开仓库（2026-12-23）**。公开文档不写凭据、令牌、私有服务器路径、systemd 单元路径或具体权限范围；只保留治理层面的风险描述（如“仓库外定时服务使用权限偏大的所有者凭据”）。原始证据中的敏感位置已改为通用描述 | 本更正 PR；08 章 §一、CI-07、§五；`evidence/ci.md` |

## 五、限制与未验证事项

### 5.1 未运行的内容

- 未运行任何构建、类型检查、单元测试、界面测试、模拟器、性能基准或工作流。
- 未在真机上验证。Apple Pencil 延迟、压感、手掌拒绝、120 Hz 帧稳定性、耗电与发热均未测。
- 未截图，未使用 VoiceOver，未测试 iPhone 尺寸、分屏与窄窗口。
- 未访问任何产品数据，未向任何外部服务发送资料。

### 5.2 CI 数据的限制

- 自托管 Mac 运行器的完整统计只覆盖 2026-12-19 之后的约 3.48 天。此前的数据反映迁移前的托管 runner 状态。
- 作业与运行数据来自 GitHub 只读 API。部分产物有保留期限制，因此批次命中率无法精确测量。
- 所有自托管标签共享同一台 Apple Silicon Mac；标签占用率不能单独证明整机容量，排队时间不能单独证明根因（CI-03 为待核对假设）。
- 58 份失败日志中，31 份为功能断言，14 份为界面准备问题，13 份未分类。近期（2026-12-19 之后）的失败日志断言信息不可用。
- 计算结果依赖本地脚本（`notes/scripts/`），原始数据（`notes/ci-data/`）不随仓库提交。

### 5.3 其他限制

- 结构近似重复的扫描（306 个 Swift 文件，0 对超过阈值）只能发现结构相似的代码，**不能发现语义重复**。
- 网页端（`src/`、`compat/`、网页测试）按用户指示未纳入。
- 服务端只审计了与 iOS 登录、同步、删除直接相关的路径。
- 本报告中的日期以 2026-12-23 为准。基线提交的时间为 2026-12-23 07:37（+08）。

## 六、审计阶段遵守的约束与仓库状态

- 审计阶段未修改任何生产代码，未重构，未删除功能。
- 审计阶段未提交、未推送、未创建 PR，未合并任何 PR。后续的文档更正分支只修改 `docs/audit/` 与 `changes/development/` 条目，不修改生产代码。
- 未触发、取消或重跑任何工作流，未修改仓库设置或分支保护。
- 未操作专用 Mac 的账户、钥匙串、设备或共享目录。未使用 SSH。
- 未读取、打印或存储任何凭据、令牌或密钥的内容。报告只记录脱敏后的配置与权限概要。
- 所有读取仓库的操作均为只读。
- 审计阶段仓库状态：HEAD 为 `2e6f564f`；工作树中只有未跟踪的 `docs/audit/2026-12-23-2e6f564/`。

**公开仓库的注意事项（D9，2026-12-23 已采纳默认）**：本报告已随公开仓库提交；更正分支对 CI 安全态势、自动合并服务的凭据权限与旧分支工作流登记采用脱敏描述，不写凭据、令牌、私有服务器路径、systemd 单元路径或具体权限范围。保留的是治理层面的风险与改进建议（见 [08 章 §五](08-CI-CD-AND-RUNNERS.md)）。

## 七、对任务书 §八反向复核问题的回答

**1. 是否遗漏了任何重要模块？**
是。最明显的遗漏包括：`Journal/`、`Ink/Graph*`、`NoteOCR/` 的运行时成本与搜索的性能、多窗口并发、Drive 与 iCloud 的完整链路、游客数据复制、退出登录后的异步收尾、历史兼容层、第三方依赖的必要性、循环依赖、隐私清单。学生场景中，任务书的 6 项需要追踪的场景在第二节中有对应的状态。这些遗漏列在第 1.3、1.4 节，不能解读为“没有问题”。

**2. 是否过度相信现有文档？**
有过。`docs/architecture.md` 只抽查了路径，`docs/module-boundaries.md` 未核对。UX 线摘要的计数与其表格不一致，以表格为准。`docs/ios-test-audit.md` 的“473 条离线方法”与当前 625 个测试方法的口径不同，需要区分。`docs/macos-runner.md` 中“所有任务在专用 Mac 上执行”的说法，与迁移前的数据冲突（CI-05）。`docs/product/` 下的 UX_AUDIT、UX_BACKLOG、USER_JOURNEYS 固定在 `5e174db` 基线，`docs/ios-test-audit.md` 固定在 `7ba17b1` 基线；它们只能作为对照，不能作为现状。

**3. 是否过度依赖历史设计？**
部分是。PERF-03 的同步屏障被保留，依据是代码注释与产品原则 8，但屏障的实际耗时未测。批次拼批被标为“暂不删除”，依据是历史数据的不确定性，而不是其收益已被证明。CAS 与双代恢复等设计的保留，有故障注入与字节比对测试作为证据；但测试是否覆盖了全部失败模式，未被证明。

**4. 是否存在证据不足的结论？**
有。所有性能结论都是源码确认，没有测量。CI-01 未复现，只有测试断言与源码证据；CI-02 经源码复核已撤回；CI-03 的根因为待核对假设（占用率不能单独证明整机容量或根因）。FLOW-01 的渲染未验证。UX-08、UX-09 已由主审独立复核并修正范围与语义。TEST-10 证据不足，已降级。AI-05 为源码推演。SRV-01 的严重度取决于合规解释，P1 是基于合规文档的要求。以上均在各章的证据状态中标注。

**5. 是否把个人技术偏好当成工程缺陷？**
有风险，已尽量避免。文件行数（CODE-01）只是线索，报告明确不以行数作为重构理由。“设置页 8 页”与“诊断项在学生设置中”属于产品判断（产品原则 4），不是技术缺陷。iOS 披露是否点名第三方，属于合规判断（D12），已标注为非缺陷结论。CODE-05 是风险低的整洁问题。

**6. 是否提出了不必要的重构？**
可能有。(a) `pageMetadata` 作为新的保存意图是否必要，取决于存储线的确认；如果页码可以沿用现有路径，就不需要新类型。(b) 入口收敛（T2-6 至 T2-9）是否值得，取决于真机验证与学生的实际使用；如果文案与分组已能满足目标，应优先选择更小的改动。(c) CI 控制面收敛（T4-5）依赖拼批对比的数据。以上都已标为依赖测量或决策。

**7. 是否遗漏了学生实际使用时最痛苦的问题？**
可能有。最可能痛苦的候选（笔迹延迟、大型笔记打开时间、长时间平移时的保存抖动）都依赖测量，本轮无法判断真实的痛感大小。iPhone 体验未覆盖（UX-16）。已经列出的学生痛点包括：录音被打断（UX-01）、录音在锁屏时停止（FLOW-03）、教程找不到按钮（UX-07）、助教撤销入口消失（AI-01）、录音写盘失败的提示不可理解（FLOW-07）。

**8. 是否在简化过程中损害了现有功能？**
本报告没有建议删除任何功能。所有入口收敛都要求功能对照表，并要求每个原入口都有等价路径（T2-6 至 T2-8）。不过，T1-8（诊断项移出）与 T2-11（设置重组）会改变功能的可发现性，需要所有者决定（D10）。CI 简化（T4-5）可能削弱覆盖，已要求覆盖对照表。

**9. 如果完全由另一位资深工程师复核，哪些结论最容易受到质疑？**
（1）“`changed()` 默认等于整本保存”的写放大结论，依赖完整检查点的实际成本，尚未测量；普通 pen/marker 笔画在 `mayAppend` 时走增量，触发面已按第 44 项收窄。（2）PERF-03 的降级与性能线排序不同，属于判断；后台非活跃阶段实际走 `saveForInactivity()` 的异步后台任务路径，同步 `save()` 仅保留给需要否决权的切本/离开路径与回退。（3）“没有 P0”的结论依赖源码阅读，未经设备与数据丢失注入验证，并且有 6 个场景没有完成追踪。（4）CI-03 的 P90 有两个口径（86 分钟与 20 分钟），依赖时间窗口与样本定义；标签共享同一台 Mac，占用率不能单独证明整机容量，排队时间不能单独证明根因。（5）694 个托管作业的解读：它属于迁移前历史，是否影响当前安全，需要确认。（6）SRV-01 的严重度依赖合规解释。（7）UX-01 与 FLOW-03 的 P1 评级是产品判断，是否属于“缺陷”存在争议。（8）“测试能保证什么”的判断来自测试代码阅读，未运行测试。（9）重复代码“0 对”的结论只覆盖结构重复。

## 八、证据文件与复现方法

- `evidence/` 下 7 份笔记是各审计线的原始记录。本轮保留原始记录，并在受影响处加入【复核更正】说明或更正明显过时表述；主审的修正统一记录在本章第四节，并在正文中注明。证据笔记中的更正与正文一致。
- 原始数据与脚本位于仓库之外的本地目录，不随仓库提交：运行与作业数据、失败日志、自动合并日志（`notes/ci-data/`），以及指标与扫描脚本（`notes/scripts/`）。
- CI 指标的复现需要 GitHub 只读访问。口径与时间窗口见 [08 章 §一](08-CI-CD-AND-RUNNERS.md)。
- 本轮没有提供任何可以直接运行的测试命令。后续验证请按第 11 章的任务卡，通过专用 Mac 的 GitHub Actions 执行。
