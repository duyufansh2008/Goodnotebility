# 01 · 产品目标、实际架构与模块判断（iOS）

基线：`main@2e6f564`。范围：原生 iPad/iPhone App（`ios/`）。网页端不在本轮范围（用户指示）。

## 一、产品目标与当前实现的对应

学生的核心使用路径是：打开上次的笔记 → 直接书写 → 导入讲义并批注 → 录音与翻页 → 课后搜索和复习 → 备份或导出。

| 产品原则 | 当前实现的情况 | 判断 |
|---|---|---|
| 1 用户目标优先 | 首页直接新建、直接书写；教程与隐私说明可跳过 | 基本成立（J01 路径已验证源码路径，未真机） |
| 2 自动化优先 | 自动保存、自动索引、自动命名（需用户点击）、AI 外发需授权 | 大部分成立；保存路径的写放大与“自动”之间有张力（PERF-01/02） |
| 3 最小认知负荷 | 设置 8 页、约 25 个控件；同一概念 5 个名称；两个题目界面 | **不成立**（UX-05、UX-09、UX-11） |
| 4 渐进式披露 | 诊断性能页在学生设置中可见 | **不成立**（UX-10） |
| 5 原生体验优先 | PencilKit 负责实时出墨；UIPencilInteraction 处理 tap/squeeze；系统分享与文件选择 | 成立，是本项目最值得保留的部分 |
| 6 全局一致性 | 文案与按钮名不一致（UX-07）；同一操作多入口（UX-03、UX-04） | **不成立** |
| 7 功能存在有理由 | 大量功能模块（助教、图形、题目本、录音、OCR）；部分界面入口重复 | 需要所有者决定低频功能去留，本轮不建议删除 |
| 8 安全与可恢复 | 双代恢复、CAS 写入、不覆盖备份、草稿隔离（见第 05 章） | **总体成立**，是最强的一面 |
| 9 体验必须经过验证 | 625 个 XCTest，但没有性能门禁，真机路径未覆盖（见第 07 章） | 部分成立 |

## 二、实际架构（基于源码，非文档）

### 2.1 模块与规模

| 目录 | Swift 文件 | 主要职责 | 最大文件（行） |
|---|---|---|---|
| `Assistant/` | 43 | AI 助教、题目本、外发授权、模型设置 | `AssistantPanel.swift` 2191 |
| `Canvas/` | 29 | 画布控制器、保存、页面、撤销、对象、PDF 页 | `CanvasController.swift` 929 |
| `Sync/` | 25 | iCloud/Drive 同步、账户、合并 | `CloudAccount.swift` 1338 |
| `App/` | 22 | 应用入口、首页、书架、编辑器场景、生命周期 | `HomeView.swift` 561 |
| `Storage/` | 20 | 存档、恢复、索引、录音、备份 | `RecordingSession.swift` 984 |
| `Ink/` | 18 | 笔迹模型、采样、图形与数学图形 | `MathGraph.swift` 1124 |
| `Documents/` | 17 | PDF/Office/电子书导入导出、批注 | `DocsRender.swift` 992 |
| `Search/` | 16 | 本机索引、OCR 结果、搜索界面 | `SearchIndex.swift` 985 |
| `Settings/` | 8 | 设置、教程、诊断 | `SettingsScreen.swift` 901 |
| `Journal/` | 3 | 日记相关 | `JournalModel.swift` 594 |

合计 201 个 Swift 文件、约 6.3 万行；字符串表约 4.1 万行。测试 85 个文件、19,207 行；UI 测试 13 个文件、2,633 行；`func test` 共 625 个。

### 2.2 核心对象与所有权

- **`CanvasController`**（`Canvas/CanvasController.swift`）：一个打开的笔记的编辑状态中心。它同时持有 PencilKit 绘图、页面布局、选中对象、撤销历史、保存状态和 UI 发布属性。通过大量 extension 分散在 `CanvasSaving`、`CanvasPages`、`CanvasViewport`、`CanvasDocuments`、`CanvasEditing` 等文件中。**它是事实上的上帝对象**，但目前行为基本可用。
- **`BoardStore` / `BoardArchive`**（`Storage/`）：笔记的持久化边界。检查点（checkpoint）是完整文件，日志（journal）是增量追加。写入使用 CAS（比较并交换）式的期望值校验。
- **`Library`**（`Storage/Library.swift`）：书架索引与同步安装入口。
- **`WritingDesk`**（`App/WritingDesk.swift`）：编辑器视图层，负责前后台切换（`scenePhase`）、切本、锁屏等生命周期收尾。
- **`RecordingSession`**（`Storage/RecordingSession.swift`）：录音会话，与画布通过 `board.voice` 相连。
- **`AssistantPanel` / `AssistantService` / `AssistantTools`**（`Assistant/`）：助教的视图、请求、工具调用与写回。写回通过 `CanvasEditing.applyTutor` 进入画布事务。

### 2.3 一次真实操作的数据流

以「在画布上写一笔」为例（源码路径，未运行验证）：

```mermaid
flowchart TD
  PK[PencilKit 出墨<br/>系统实时渲染] --> CHG[CanvasController.changed<br/>设置 pendingScope / contentRevision]
  CHG -->|debounce 约 450 ms，最长 2 s| WS[writeSnapshot @MainActor]
  WS -->|仅视口变化或可追加笔迹| JN[saveInkSuffix：追加 journal<br/>CAS 校验 base UUID]
  WS -->|其他情况| CK[saveRevision：完整检查点<br/>publishCheckpoint]
  CK --> HL[旧版本硬链接到 .previous<br/>切换 recovery slot]
  JN --> ARC[archiveAutosave：历史硬链接<br/>5 分钟节流，保留 12 个]
  CK --> ARC
  SYNC[CloudAccount.syncInactive / merge] --> INS[Library.installSync]
  INS --> SNAP[snapshotHistory]
  INS --> IDX[索引 Library.json 原子写]
  INS --> BI[BoardStore.install → publishCheckpoint<br/>同一 CAS 路径]
  BI --> CUR[写同步游标 CloudCheckpoint]
  LEAVE[切本 / 锁屏 / 后台] -->|同步 save，writer.sync| WC[writeCheckpoint 完整检查点]
```

要点：

1. 写笔与保存共用同一个 `changed()` 入口，它是整个编辑器最关键的“状态变更通知”。
2. 同一份笔记的两种持久化形态（完整检查点与增量日志）由 `changed()` 的参数决定，**参数选择是架构中最脆弱的一点**：默认参数 `incremental: false, viewportOnly: false, scope: .all` 会走整本保存。PERF-01 和 PERF-06 都源于此。
3. 同步路径与本机编辑路径最终汇合于 `BoardStore.publishCheckpoint`，这是正确的：同一个 CAS 保护两条写入来源。

### 2.4 单一数据源是否成立

**部分成立。**

- 笔记内容的权威来源是磁盘上的检查点加日志，这一点清楚，并通过 CAS 保证。
- 但编辑中的“当前状态”分散在多处：`CanvasController` 的 `@Published` 属性、PencilKit 的 `PKDrawing`、`WritingDesk` 的视图状态、`AssistantPanel` 的 `@State`（例如撤销凭据，见 AI-01）。
- 业务判断依赖显示名（UX-05，CODE-03）。这是一种“第二数据源”：字符串既是 UI 又是逻辑键。

### 2.5 并发与线程

- 大部分编辑器状态位于主线程（`@MainActor`）。
- 持久化使用一个串行写入队列；切本、锁屏路径通过 `writer.sync` 在主线程同步等待（PERF-03，有意设计）。
- PDF 栅格器是 actor（PERF-09），与主线程隔离。
- 同步的异步边界用 `generation` 与 `subject` 守卫（数据线确认的保留设计 P-KEEP-6）。

这套模型的优点是正确性边界清楚；代价是主线程上存在同步等待，且 `CanvasController` 的状态面过宽。

## 三、模块判断

判断使用任务书要求的五档：**保留 / 局部优化 / 重新组织 / 深度重构 / 完全重写**。

| 模块 | 判断 | 理由 | 证据 |
|---|---|---|---|
| 画布输入（PencilKit 出墨、手势、UIPencilInteraction） | **保留** | 使用系统能力，没有自研实时渲染的重复实现；`PencilTrace` 与 `InkModel` 有几何重复，但应收窄而非删除 | PERF-15，`evidence/perf.md` |
| 画布保存与检查点触发（`CanvasSaving`、`changed()` 参数） | **局部优化** | 核心机制正确，但触发参数过宽，应拆分“内容变化”与“视口/页码元数据” | PERF-01、PERF-06、PERF-07 |
| 存档与恢复（`BoardStore`、`BoardArchive`、`Library` 索引） | **保留** | CAS、UUID 绑定日志、硬链接历史、索引防误重建，是本项目最值得保留的设计 | `evidence/data.md` P-KEEP-1～5 |
| 同步（`CloudAccount`、`CloudDrive`、`CloudMerge`） | **局部优化 + 重新组织** | 代数守卫与合并前复查正确；但 `CloudAccount.swift` 1338 行职责过多；账户删除缺上游撤销（SRV-01） | `evidence/data.md` P-KEEP-6、7 |
| 助教（`Assistant/`，43 个文件） | **重新组织** | `AssistantPanel` 2191 行；撤销凭据应挂到画布事务；题目本与助教的边界需理清 | AI-01、CODE-01、CODE-02 |
| 题目本（`QuestionLedger`、`TutorMistakes`、`QuestionBoard`） | **重新组织入口，保留存储** | SQLite 事务完整（AI 线确认）；界面有两个入口指向同一存储（UX-09） | `evidence/ai.md` |
| 本机搜索（`Search/`） | **保留，局部优化** | 外发边界清楚（无 URLSession，只有模型下载）；索引与结果跳转：#369 已撤回（范围外路径，见 13 章 §四），同范围清空见 AI-13；#397 条件性（AI-08） | `evidence/ai.md` |
| 录音（`RecordingSession`、`Recording`） | **保留，产品决策** | 草稿隔离做得好；后台录音缺失是产品决策（FLOW-03） | `evidence/flow.md`，`evidence/data.md` P-KEEP-8 |
| 文档导入导出（`Documents/`） | **局部优化** | 整本与单附件导出的笔迹表现不一致（FLOW-02）；旋转页需验证（FLOW-01） | `evidence/flow.md` |
| 图形与数学（`Ink/MathGraph`、`GraphStudio`、`GraphTools`，合计 2641 行） | **未深入，建议评估隔离** | 不属于学生的基础学习路径，但与助教工具耦合；本轮未审计算法细节 | `evidence/perf.md` §8 |
| 设置与诊断（`Settings/`） | **重新组织** | 8 页、约 25 个控件；诊断暴露给学生（UX-10、UX-11） | `evidence/ux.md` |
| 首页、书架、编辑器入口（`App/`） | **局部优化** | 结构可用；文案与按钮需统一（UX-05、UX-07） | `evidence/ux.md` |
| 字符串驱动的业务判断 | **局部重写** | 应改为稳定的内部标识（UX-05、CODE-03） | `AssistantTools.swift:676-686` |
| 整个编辑器架构 | **不建议完全重写** | 见第 10 章的反对意见：重写的风险与收益不对称 | `10-REFACTORING-PROPOSAL.md` |

## 四、架构层面的系统性问题

1. **“changed() 默认等于整本保存”**：默认参数的安全侧选择正确（宁可多写不可漏写），但它把“内容变化”与“只是视口或页码变化”混在一起，导致写放大。这是 PERF-01、PERF-06、PERF-07 的共同根因。
2. **文案即逻辑**：助教按显示名和固定句式判断意图（UX-05）。同类问题可能还存在于其他字符串判断中，本轮只完整核对了助教。
3. **功能入口重复源于功能增长而非设计**：文字（两套编辑器）、题目本（两个界面）、备份（三处入口）都是逐个功能加入后没有收敛。
4. **状态面过宽**：`CanvasController` 与 `AssistantPanel` 都是状态中心。这使得“只改一处”的修改常常波及多个文件（AI-01 的撤销凭据就是典型例子）。

## 五、与历史文档的对照

- `docs/architecture.md` 的功能索引：本轮只抽查了其中少量 iOS 路径（如 `Storage/BoardStore.swift`、`Canvas/CanvasSaving.swift`），均存在。**未逐条核对全部路径**。
- `docs/module-boundaries.md`：本轮未逐条核对其数据所有权描述，因此不对其准确性下结论。
- `docs/decisions/001-native-and-web.md` 是 5 行的简短决策，决策内容（网页与原生各自独立运行、共用协议）仍成立；iOS 范围内不受影响。

## 六、未覆盖

- 未运行任何构建或测试，所有架构结论来自源码阅读。
- 未深入 `Journal/`、`Ink/Graph*` 的算法、`Search/` 的 OCR 线程模型、`NoteOCR/` 的 vendored 库（`SherpaOnnx.swift` 2726 行，属于第三方）。
- 依赖清单（`ios/Podfile`、`Podfile.lock`）只确认了存在，未逐项审计依赖必要性。
