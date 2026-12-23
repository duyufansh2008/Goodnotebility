# 数据安全 / 持久化 / 同步 / 恢复 / 撤销 / 账户隔离 — 审计笔记

基线: main@2e6f564fce4ed88f3f224c7fcbb8cf37a3b333b2
方法: 只读源码 + 调用链追踪 + gh 只读。未编译、未运行测试、未修改仓库。
注意: Issue #325/#359/#378 引用的行号基于旧基线（4131ac1 / ee75024 / 37f2540），已与当前 main 重新对照。

## 一、数据流（当前 main 实际链路）

```mermaid
flowchart TD
  UI[PencilKit / 工具栏 / 录音 finish] --> CC[CanvasController.changed]
  CC -->|debounce 450ms, 上限 2s| WS[writeSnapshot @main]
  WS -->|viewportOnly 或 可追加笔迹| SIS[saveInkSuffix → journal .ink]
  WS -->|否则| SR[saveRevision → publishCheckpoint]
  SR --> PC[publishCheckpoint: 大文件 rename / 小文件 atomic write]
  PC --> PRE[stagePredecessor: 硬链接旧版到 .previous.{0,1}]
  PC --> LIVE[rename 新 checkpoint 到 Notebook.mwpk]
  LIVE --> RP[切换 recovery slot 指针]
  RP --> JRM[删除旧 journal]
  SIS --> CJ[commitJournal, requireJournalFiles CAS]
  WS -.->|成功后| AA[archiveAutosave: 硬链接到 History, 5 分钟节流, 保留 12 个]
  SYNC[CloudAccount.syncInactive / merge] --> IS[Library.installSync]
  IS --> SNAP[snapshotHistory]
  IS --> PERS[persist 索引 Library.json 原子写]
  IS --> INST[BoardStore.install → publishCheckpoint 同一 CAS]
  INST --> CKP[写 sync 游标 CloudCheckpoint]
  CLOSE[切本 / 锁屏 / 后台] -->|同步 save, writer.sync| WC[writeCheckpoint @writer 队列]
  CLOSE -->|saveCurrentBeforeNotebookDeparture| GATE{正文 status != failed? 录音容量?}
```

## 二、值得保留的设计（有证据）

- **P-KEEP-1 检查点 + 日志的 CAS 模型**。`JournalFiles`（base + suffix 的文件身份）作为期望值，写入前在锁内重新比较（BoardStore.swift:76-78 `requireJournalFiles`，:170-178 `commitJournal`（已核对），:240-248 `publishCheckpoint`）。写者拿到的是「哪个 base 对应哪个 tail」的回执，而不是盲写。
- **P-KEEP-2 日志绑定 UUID**。journal 文件头是 base 的 UUID（BoardArchive.swift:273，BoardStore.swift:151-170 `replay`）。崩溃在两次 rename 之间时，旧 journal 因 UUID 不匹配被忽略，而不是错误地叠加到新检查点上。这是防止「旧墨迹叠到新快照」的关键，设计正确。
- **P-KEEP-3 恢复副本用硬链接 + 一字节 slot 切换**（BoardStore.swift:262-297）。新旧版本以不可变硬链接发布；指针切换是原子的；失败时保留已发布的那一对。`unlinkRecoveryFile` 只删常规文件（:288-297），避免误删 symlink。
- **P-KEEP-4 历史版本以硬链接保存**（BoardStore.swift:326-352）。依赖「检查点永远通过 rename 替换、从不原地改写」这一不变式。已核对：`.mwpk` 没有非原子写入（grep 无结果）。
- **P-KEEP-5 索引防误重建**。`NotebookIndex.open` 在索引缺失时先 `requireFreshWorkspace`，若发现 UUID 命名的笔记或 History 则拒绝重建（Library.swift:32-66）。这正是「老用户索引丢失被当作新装」的防线。
- **P-KEEP-6 同步的代数（generation）守卫**。`CloudAccount` 在每个异步边界检查 `generation == started` 与 `subject == owner`（CloudAccount.swift:46-51, 84-86, 116-117, 258-261, 301-307, 359-370, 408-423）。`syncInactive` 的 `available()` 复查当前笔记与书架成员身份（:817-819）。
- **P-KEEP-7 合并前复查本地与快照一致**。`merge()` 在主线程内对比 `merge.matchesSaved(saved)`，不一致则抛 `conflict`，不覆盖未保存的本机编辑（CloudAccount.swift:1301-1320）。
- **P-KEEP-8 录音草稿的隔离**。未完成的 m4a 进入 `.interrupted-<UUID>` 隔离目录而不是删除（RecordingSession.swift:665-676 `retireDraft`）；`recover()` 对已入库的 take 只在 `board.status == .saved` 时退役草稿（:527-534）。
- **P-KEEP-9 容量门禁已具备**（DeskActions.swift:12-19, 37-50）。`intent.decision(...)` 在对象满时阻止离开并提示「录音尚未结束」，这是对 #359 的一部分修复。
- **P-KEEP-10 共享 PDF 内容寻址与完整性校验**。`readShared` 检查 SHA-256 与字节数，拒绝符号链接（BoardArchive.swift:33-50）。

## 三、发现（编号 DATA-xx）

### DATA-01 — 录音结束失败时切本仍可离开（#359 残留部分）
- 严重度: **P2**
- 证据状态: **源码调用链确认**（门禁代码已读）；**未复现**
- 模块: Canvas / Recording / 切本
- 位置: `Canvas/DeskActions.swift:26-50`（离开门禁）、`:73-85`（`saveCurrent`，只看 `board.status == .failed`）；`Storage/RecordingSession.swift:650-661`（`finish()` 吞掉错误写入 `voice.error`），`:727`（对象数上限，硬编码 10000）、`:729-731`（保存失败才提示草稿保留）。
- 触发: 录音结束时 `commit` 抛出 `RecordingError`（非容量原因，例如 `recording.valid` 或 `item.valid` 失败）→ `voice.error` 被设置 → 用户切本 → `saveCurrent` 只看正文 `status`，正文已保存则返回 `true`，离开当前笔记。
- 根因: 门禁对「录音是否已写入」只检查了容量（`count >= limit`），没有检查最终 `commit` 是否成功。
- 影响: 草稿仍在原笔记的 `store.url.voice` 目录（RecordingSession.swift:444 `anchor`），**没有丢数据**；但用户离开时看不到失败提示，以为已录好。
- 建议: 让离开门禁读取「本次停止的录段是否已经入库」的结果（`finish` 返回 Bool 或发布 `commitFailed` 状态），失败时阻止切本并展示保留草稿的说明。不要用旧的通用录音错误每次拦截。
- 替代: 切本后在目标笔记显示「上一本有未写入的录音草稿」的横幅（需要持久化提示，成本更高）。
- 收益: 消除无声离开。成本: 小-中。回归风险: 低，但需覆盖 `RecordingNavigation` 测试。
- 验收: 用合成有效 AAC，注入 `commit` 失败（非容量），切本应被阻止或提示；草稿仍属 A；B 没有新录段；无录音/成功录音路径不变。
- 可信度说明: #359 其他论点（「对象满」）在当前 main 已修复（DeskActions.swift:37-50）。建议更新 #359 的基线与结论，不要按原文重做。

### DATA-02 — #325 描述的「跨页触发整本检查点」在当前 main 不成立（已反证）
- 严重度: 原 P2 → 当前 **P3（需测量）**
- 证据状态: **已反证（当前基线）**
- 位置: `Canvas/CanvasPages.swift:93` 只调用 `publishPage(page)`；`Canvas/CanvasController.swift:891` 的 `publishPage` 只是赋值 `@Published currentPage`，**不调用 `changed()`**，也没有 `$currentPage` 订阅者（已 grep）。滚动路径 `Canvas/CanvasViewport.swift:118/134/144` 调用的是 `changed(incremental: true, viewportOnly: true)`。
- 结论: 纯滚动跨页不会把页码变成 `pendingScope` 的 `.all`。视口保存走 `saveInkSuffix` 的小日志写入（CanvasSaving.swift:210-230）。阅读位置由 center/zoom 决定，页码由 center 推导。
- 仍需注意: 每次视口结算都会重写当前 suffix 日志（≤128 笔），频率需要真机或模拟器测量，源码无法判断成本。
- 建议: 关闭或改写 #325 为「测量视口日志写入频率」；不要按原文实施「新增轻量阅读位置存档」（会制造平行存档）。

### DATA-03 — 普通（非页工具栏）单页 PDF 导入仍用完成时的当前页（#378 的同类问题）
- 严重度: **P3**
- 证据状态: **源码调用链确认**；未在原生界面复现
- 位置: `Documents/DeskImport.swift:412`（普通导入 `origin = .ordinary`，不捕获页）；`:551` 调用 `stageDocument(candidate, picker:)`；`:238-247` 对 `board.pages != nil && pageCount <= 1` 直接 `insertPages([...])`（**无 `after:`**，`Canvas/CanvasPages.swift:307-318` 用 `currentPage`）。
- 对照: 页工具栏路径已捕获页 ID（`DeskImport.swift:62-70`，`insertToolbarSinglePDF` 用 `after: capturedPage`），#378 的原文在该路径上已修复。
- 触发: 普通导入（不从页工具栏）选择单页 PDF → 处理期间翻页 → 完成时插入到新页后。
- 注意: 产品上「插在哪页」对普通导入本身未定义（选择时的页、完成时的页都可辩护）。需要产品决定而不只是技术修复。
- 建议: 在产品原则下明确「普通导入的插入位置」，统一为选择时捕获页 ID 并复用 `capturedPage` 的同一套检查。

### DATA-04 — 同步改名与正文安装不是原子的
- 严重度: **P3**
- 证据状态: **源码确认**（Library.swift:289-311）
- 位置: `Storage/Library.swift:303`（先 `persist(updated)` 写索引改名）→ `:305`（`BoardStore.install`）→ 失败时 `:307 try? persist(old)` 忽略回滚错误。
- 影响: 若回滚也失败，书架显示的新标题与正文旧内容不一致；正文不会丢失，`installSync` 的 `replacing` CAS 仍保护正文。
- 建议: 把改名放到正文安装成功之后（或索引写入失败视作整体失败并保留旧标题）。

### DATA-05 — 共享 PDF 目录没有回收路径（存储与隐私语义待核实）
- 严重度: **P2（待核实）**
- 证据状态: **源码确认「没有删除 SharedPDF 的代码」**（grep `SharedPDF`/`assetFolder`，只有读写引用，BoardArchive.swift:27, 51-70）；**「用户永久删除笔记后字节仍保留」未核实**——仓库里笔记的删除是否等于 `.mwpk` 删除需要逐个确认。
- 影响（若成立）: 内容寻址的 PDF 副本只增不减，学生删除笔记后 PDF 原件仍在设备上，既占空间又与「删除」的用户预期不一致。
- 建议: 先核实删除语义（`Library.archive` 是归档；永久删除路径需找到）。若确实不回收，设计引用计数或基于可达性的回收，并纳入「删除」的验收。
- 当前不能下 P1 结论。

### DATA-06 — 切本/锁屏的同步保存在主线程上等待完整检查点
- 严重度: **P2（性能与数据交叉）**
- 证据状态: **源码确认**；耗时未测量
- 位置: `Canvas/CanvasSaving.swift:378-386` `writeCheckpoint` 在 `sequence.writer.sync` 上执行完整 `saveRevision`；`:354-364` `save()` 从主线程调用。
- 影响: 大笔记的完整编码（PencilKit + PDF 引用）会在切本或锁屏路径阻塞主线程；若后台写队列上已有排队的自动保存，等待时间会叠加。
- 建议: 对已有稳定检查点的情形，让离开前只需要等待队列中的现有写入、完成后再决定是否需要完整检查点；测量 P95 后决定。交给性能审计线。

### DATA-07 — 录音对象上限在两处不一致
- 严重度: **P3**
- 证据状态: **源码确认**
- 位置: `Storage/RecordingSession.swift:727`（硬编码 `10000`）vs `Storage/BoardStore.swift:21`（`blockLimit` 对练习版是 250,000）；门禁 `DeskActions.swift:33-50` 只对 `ordinary` 生效。
- 影响: 当前因为练习版被排除在门禁之外，尚无可见错误。若将来放开练习版录音，就会出现「门禁放行、commit 拒绝」的错位。
- 建议: 把上限读取为 `store.blockLimit`，与门禁共享同一常量。

## 四、未覆盖 / 未检查（诚实清单）

已读源码（静态）:
- Storage: BoardStore（全文）、Library（索引/激活/同步安装/add/persist）、BoardArchive（写入/共享资产的主路径）、RecordingSession（checkpoint/recover/finish/commit/retireDraft）、Board.swift（hasPrefix/cumulativeSuffix 片段）
- Canvas: CanvasSaving（全文主要路径）、CanvasInkInput（captureNativeChanges）、CanvasViewport（scroll→changed）、CanvasPages（showPage/insertPages 片段）、DeskActions（离开门禁）
- Sync: CloudAccount（logout/clear、syncShelf、syncInactive、merge、importRemote、generation 守卫）
- Documents: DeskImport（stageDocument、insertToolbarSinglePDF、origin）
- App: DeskLifecycle（NotebookShadowCheckpoint 调试入口）

未读 / 未核实:
- `Storage/LibraryHistory.swift`、`Storage/BoardRecovery.swift`、`Storage/NotebookBackup.swift`（备份/恢复主路径只看了调用方）
- `Storage/NotebookChangeSet.swift`、`Journal/*`（日记模块的持久化未审）
- `Sync/CloudDrive.swift`、`CloudCheckpoint.swift`、`CloudMerge.swift`、`DriveV2Staging.swift`、`ICloudAutoBackup.swift`（只看了 CloudAccount 的入口）
- `Sync/NotebookMirror.swift` 与旧网页 `compat/previous/`（只确认存在）
- `shared/` 的存档协议（未逐字段核对与 Swift 端的一致性）
- `App/PersonalShelf.swift`、`App/ShelfThumbnail.swift`（书架缩略图与索引的一致性）
- 游客与账户的隔离：只看了 `Library.key(subject)` 的哈希目录与 `activate` 的入口，未逐条追踪 `copyGuests`。
- 测试：未运行。仅统计：`ios/MilesWriteTests` 共约 596 个 test 函数；注入故障的测试在 `StorageTransactionTests`、`BoardTests/{BoardAutosave,CheckpointRecovery,ShelfArchive,RecordingCapture,RecordingNavigation}`、`DocsTests/ReaderCheckpoints`。覆盖结论需要交给测试审计线逐个判断。

## 五、下一步（数据线视角）

1. 核实笔记永久删除语义（DATA-05），找到 `.mwpk` 与 `SharedPDF` 的引用关系。
2. 读 `LibraryHistory` / `BoardRecovery` 的恢复链，确认「恢复副本」不会覆盖原件。
3. 读 `NotebookChangeSet` 与 `CanvasSaving` 中 `durableChanges` 的使用，确认镜像与同步不会把迟到结果当成当前版本。
4. 对照 `shared/` 的协议字段与 Swift 解码，检查旧版本兼容（`version` 字段与未知字段策略）。
