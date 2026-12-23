# AI 审计线：AI 助教 / 本机搜索 / OCR / 题目本 / 外发边界 / 密钥与日志
基线 main@2e6f564。方法：静态阅读 + gh 只读。未安装、未编译、未运行、未改仓库。未打印任何密钥。
证据状态取值：已由源码与完整调用链确认 / 源码推演未实跑 / 理论风险 / 需真机或额外权限验证 / 已被反证。

## 一、结论摘要
- 外发隐私设计是本线最强的部分（隐私政策已点名 To-Tokens，原疑点撤回）：接收方核验先于授权，授权按「接收方 + 类别 + epoch」记录，撤销会换 epoch 并让旧授权失效；名称建议只在用户点击时外发，「自动命名」仅本地运行。
- 服务端限流与 IP 来源可信（nginx 覆盖 X-Real-IP）；API 密钥存钥匙串且设备专属、不同步、不进日志。
- 发现 1 个 P1 级可恢复性缺口（写回撤销入口只存内存）但有系统撤销兜底，降为 P2 实际影响；1 个 P2 数据删除文案/不可逆问题；其余为 Issue 已登记的 P3。

## 二、外发数据清单（代码事实）
| 路径 | 触发 | 接收方 | 数据 | 授权 | 证据 |
|---|---|---|---|---|---|
| 托管助教（ask） | 用户发送提问 | miles.bar /write/api/admin/ask → ChatKit 内部 socket | 问题文字、截图 JPEG（≤5MB）、附件页、画板目录/文字/图形数据、学习记忆、对话历史(≤6条)、录音转写(不含音频) | TutorDisclosure 按类别逐项授权，接收方先经 /ios/ai-recipient 核验为 to-tokens-v1 | AssistantService.swift:486-500,725-735；AssistantService.swift:216-235 |
| 托管命名（name） | 用户点「根据当前画面建议名称」 | miles.bar 后端 → totokens.cc gpt-6.2-sol | 画布截图（≤2 页）+ 最多 2400 字笔记文字 | 同上，类别 .naming+.materials | assistant.mjs:152-170；DeskTutor.swift:114-130 |
| 自定义模型 | 用户配置 | 用户自填 HTTPS 地址 | 同上，密钥作为 Bearer | 每接收方独立授权；接口地址禁止含凭据/参数 | AssistantService.swift:800+ TutorProvider.endpoint |
| 公开资料查询 | 用户提问需要网页 | Apple/托管/中继 | 仅问题文字（不含笔记内容） | 独立 WebPermit，撤销即失效 | TutorDelivery.swift:1-20；AssistantService.swift:255-300 |
| 本机搜索/OCR | 自动索引 | 无上传 | — | — | Search/ 与 Ink/ 中无 URLSession，仅模型下载 |
| 模型资产下载 | 用户开启本机识别 | huggingface.co（固定 revision）、miles.bar 备用 | 无用户数据，仅拉取模型 | 摘要+字节数校验 | SearchModel.swift:145-220,306；OCRManagedPacks.swift:32,79 |

注：「totokens.cc」是服务端转发的第三方中转，iOS 侧文案 `TutorDisclosure.message` 只写「截图、附件页面…」，未点名该中转方；需由隐私文案负责人核对（已撤回 AI-04，隐私政策已点名）。

## 三、发现

### AI-01 [P2][已由源码确认] 助教写回的「撤销助教操作」入口只存在于内存，切换对话后丢失
- 模块：Assistant / 画布撤销
- 证据：AssistantPanel.swift:54 `@State private var receipt`；:473、:863 在 resetTools/select 中置 nil；:931 仅在 `receipt != nil` 时显示按钮。写入走 CanvasEditing.swift:149-171 `applyTutor`，其中 `installPages` 注册了系统 undo（CanvasPages.swift:254）。
- 触发：助教写入一个答案 → 切到另一个历史对话或新对话 → 原写入无法用助教内按钮撤销。
- 缓解：写入仍注册系统撤销栈（CanvasPages.swift:254 与 CanvasEditing.swift:141），用户可用系统撤销；因此不是不可撤销。
- 实际影响：学生找不到撤销入口的概率较高，且系统撤销栈中若中间又有其它编辑，回退顺序会被打乱。
- 根因：撤销凭据是视图状态而不是画板事务的一部分。
- 建议：把 TutorReceipt 挂到画板事务（或每个 turn 的 `added` 记录）上，按 turn 提供「撤销此次写入」，并在撤销前校验当前页仍与 after 状态一致。
- 验收：写入 → 切对话 → 回原对话仍可撤销；撤销后画板与写入前逐字节一致；中间有他处编辑时拒绝撤销并说明。
- 替代：仅在界面明示「用系统撤销」。
- 成本：中；回归风险：中（画布事务）。
- 证据可信度：源码已确认；行为未实跑。

### AI-02 [P2][已由源码确认] 题目本删除是不可恢复的硬删除，确认文案未明确说明
- 模块：题目本 / 数据安全
- 证据：TutorMistakes.swift:1185-1189 确认框文案「题目和复习记录将被移除，白板上的笔迹会保留」；QuestionLedger.swift:425-440 `remove` 直接 DELETE cards/links/faces/insights 和 review_drafts，无软删除；QuestionBoard.swift:943-946 同文案。
- 影响：学生误删题目与复习历史无法恢复，文案未写「不能撤销」。
- 同时注意：确认文案的「白板上的笔迹会保留」是有意设计（不删画板），符合预期，应保留。
- 建议：文案改为「删除后不能恢复，白板笔迹保留」；评估 7 天软删除回收，或至少在删除后提供 Snackbar 式撤销（仅限本次会话）。
- 验收：删除后可在窗口内撤销，或确认框明示不可恢复。
- 证据可信度：源码已确认。

### AI-03 [P3][已由源码确认] 题目本 WAL/SHM 文件保护仅对已存在文件生效
- 证据：QuestionLedger.swift:185-196 `protectDatabaseFiles` 只对当前存在的 `-wal/-shm/-journal` 设置 `FileProtectionType.complete`，若 SQLite 之后新建这些文件，代码不再补设（调用时机需看 init 中何时调用）。
- 状态：需真机验证，确认 init 调用顺序与新建文件的保护等级（需设备解锁后读取的场景）。
- 影响：理论上锁屏期间的数据库附属文件保护等级可能弱于主库。

### AI-04 [已撤回] 原判断「第三方中转未点名」不成立
- 复核结果：网页隐私政策 src/app/privacy-copy.ts（简中/繁中/英文三份）明确写明「经 Goodnotebility 转交给 To-Tokens（totokens.cc）」，并列出发送的问题、截图、附件预览、画板目录等；命名路径也写明发送「少量画板文字、文件名和必要的缩小预览」。docs/ios-release-compliance.md:9 亦记录了第三方 AI 授权设计。
- 仍需核对的小差异（P3，文案）：网页文案称「AI 自动命名默认关闭，可在设置的账户页单独开启」，而 iOS 设置「自动命名」开关默认为 true（SettingsScreen.swift:106），但该开关只做本地命名（Library.swift:431-440，不外发）。外发命名是用户点击「根据当前画面建议名称」触发的。两者不冲突，但「自动命名」一词在两端含义不同，易误解。建议 iOS 将该开关文案改为「用第一段文字本机命名」以免与 AI 命名混淆。
- 另：iOS 托管路径 AssistantService.swift:486 的授权标签写作「miles.bar → To-Tokens」，与政策一致。

### AI-05 [P3][源码推演] Issue #355 首问失败后重开无法重试（我的复核）
- 证据：AssistantPanel.swift:365-401 `loadConversation` 在重开时调用 `request.restoreRetry`（仅当 TutorDraftCache 命中）；`TutorDraftCache`（TutorDelivery.swift:349-366）只保存在内存、最多 4 项，`clear()` 不被持久化；因此「完全关闭助教后重开」时 cached 为 nil，原计划不会被恢复。
- 与 Issue 的关系：Issue 描述的「重开后点重试提示发送范围已变化」与本路径一致；我另外确认缓存是纯内存，关闭 App 后更不会保留，所以 Issue 只说明了「关闭助教」场景，App 退出后问题原文只能手动重发。
- 判断：问题存在，维持 P2（Issue 标注）；修复方向见 Issue，不建议放宽发送范围比对。
- 证据可信度：源码推演，未实跑。

### AI-06 [P3][Issue 已登记] #369 本机搜索范围外完成识别会清空当前结果
- 复核：需要看 SearchModel 对 `changed` 的广播；我未逐行追踪，维持 Issue 的源码推演结论，证据可信度中。

### AI-07 [P3][Issue 已登记] #390 关闭手写搜索后，已入场的自动索引仍会识别下一行
- 复核：SearchIndex.swift:216-236 的 `warm` 在入场前检查 `InkOptions.enabled`，但入场后的下一行是否再次检查需逐行核对；中等可信。

### AI-08 [P3][Issue 已登记] #397 编辑命中文字框后返回结果不再定位
- 复核：DeskSearch.swift（48 行）持有待跳转目标；按 AGENTS 规则跳转前复核对象，因此「不猜另一条」的预期与代码规则一致。可信度中。

### AI-09 [P3][Issue 已登记] #399 从笔记返回书架未结束朗读
- 复核：TutorSpeech.swift（78 行）独占朗读；需要确认 DeskControls 返回书架是否调用 `speech.stop`。未核实，可信度低-中。

### AI-10 [P2][已由源码确认] 名称建议路径的 `context` 参数在界面发送 `""` 时，服务端仍依赖截图
- 证据：DeskTutor.swift:121-124 `context: ""`；assistant.mjs:116-120 对 naming 要求 `!pages.length && !data.context.trim()` 才报错，因此仅截图即可通过。
- 判断：这是设计选择（截图命名），授权类别 .materials 已覆盖；不构成缺陷，但文案「用于命名的笔记文字」与实际只发截图的情况略有出入，属于文案一致性 P3。

## 四、值得保留的设计（逐条有源码证据）
1. **外发前核验接收方**：AssistantService.swift:725-735 在发送内容前先请求 `/ios/ai-recipient`，服务端 assistant.mjs:50-53 仅在 ChatKit 内部确认后返回；失败即「未发送」。
2. **授权按类别 + 接收方 + epoch**：AssistantService.swift:216-235（类别位集）、255-330（TutorPermissions：撤销时换 epoch，旧授权无效；pending 防重入）。
3. **授权后再次校验**：AssistantService.swift:355-370 `approve` 返回闭包，每次发送前 `permits` 与 `validate` 复查。
4. **密钥设备专属**：AssistantService.swift:636-690 钥匙串 `ThisDeviceOnly`、`Synchronizable=false`、按账户哈希分区；路由在读取凭据前先校验模型选择（:697-705）。
5. **日志无敏感字段**：iOS 助教/搜索目录无 print/NSLog/os_log；服务端 nginx 对 Google 回调关闭 access_log（deploy/write.conf:64），`/write/api/ask` 未显式关闭（见 AI-11，只记 URL 与状态，不记请求体）。
6. **限流 IP 不可伪造**：deploy/write.conf:55,74 覆盖 X-Real-IP；assistant.mjs 配额分 naming / direct 并保留直接提问额度（:98-106）。
7. **服务端输入结构严格**：assistant.mjs:59-96 对图片做 JPEG 头、尺寸、大小校验，history 角色交替校验，`textOnly`/`omitCapture` 等模式显式白名单。
8. **模型资产可校验**：SearchModel.swift:197-205 固定 digest，OCRManagedPacks.swift:32,79 校验字节数与 SHA256；字典文件用固定 yamlHash 校验。
9. **搜索索引写入前复核版本**：SearchIndex.swift:395-404,540-558 对 revision、journalFiles、epoch 多次比对，避免陈旧结果写回。
10. **本机搜索不联网**：Search/ 与 Ink/ 无网络调用，仅模型资产下载。
11. **画布写回门控**：TutorEdit.consume 要求 proposal 标识匹配，原件不一致则拒绝（AssistantTools.swift:13-20）。

## 五、AI-11 [P3][待核实] ask 路由的 access_log
- deploy/write.conf:37-50 `location = /write/api/ask` 没有 `access_log off`（只有 Google callback 有）。nginx 默认访问日志记录 URL/状态/大小，不记录请求体，因此不泄露提问内容；但 URL 不含敏感参数，风险低。结论：无需改动，记录仅作备查。

## 六、模块判断（重构倾向）
- Assistant 目录约 1.6 万行 Swift（wc 实测 15911 行），Search 目录约 4442 行：**局部优化 → 重新组织**。授权/路由/审计设计成熟，但单文件过大（AssistantPanel 2191 行、TutorMistakes 1286 行、AssistantService 1104 行），撤销与回复状态分散在 AssistantPanel 的 @State 中，应收敛为会话级状态机。
- Search：**保留核心，局部优化**。索引版本模型清晰；SearchModel（567）与 SearchService 职责可进一步拆分。
- 题目本 QuestionLedger：**保留**，SQLite 事务设计完整；删除语义需升级（AI-02）。
- 服务端 assistant.mjs（178 行）：**保留**，但 naming 与 ask 混在一个 handle 中，可读性偏低，不建议为重构而重构。

## 七、未覆盖 / 未验证
- 未运行任何代码，未验证 Issue 的复现步骤。
- 未读 TutorRelayWeb.swift 全文、TutorWeb.swift 全文（公开资料路径仅抽样）。
- 已核对网页隐私政策与 ios-release-compliance.md；未核对 App Store 隐私标签实际填写内容。
- 未核对 chatkit 服务（ios 外、服务器 ChatKit 进程）的日志策略，该进程未在仓库内（chatkit/ 目录需单独看）。
- 未审计 NoteOCR 的 sherpa-onnx 调用路径（Vendor 为第三方，仅确认其存在）。
- 未核对 GraphTutor / MathGraph 的外发内容（若走托管需同样授权，未验证）。
- 未核对 server/tutor-web.mjs 的 Tavily 付费 key 处理（TUTOR_TAVILY_KEY 只从环境读取，未进日志，但未核实是否回传错误信息）。
