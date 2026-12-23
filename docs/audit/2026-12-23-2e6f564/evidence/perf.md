# 性能、流畅度、能耗与编辑器/画布架构审计（PERF 线）

- 基线：`main@2e6f564fce4ed88f3f224c7fcbb8cf37a3b333b2`（克隆于 `/root/gn-audit/repo`）
- 方法：只读静态审计。未安装依赖、未编译、未运行 XCTest、未在真机或模拟器测量。gh 仅做只读查询。
- 证据标签：**已实测 / 源码确认 / 推断 / 待验证 / 已反证**。本文所有条目目前都不是“已实测”。下文“源码确认”仅表示调用链在源码中存在，不代表耗时已量化。
- 不编造任何毫秒数、百分比或能耗数字。

---

## 0. 结论摘要

1. **编辑器的核心设计方向是对的。** 实时书写交给 PencilKit，画布状态由 `@MainActor` 控制器持有，保存走单一串行写入队列并带回执 CAS，增量 journal 有 128 笔上限，对象拖动预览不发布 `@Published`，PDF 可见页与邻页预取分开准入。这些都是应当保留的设计（见第 7 节）。
2. **最需要优先验证的三个风险都在保存路径上，而不在输入路径上。**
   - 非增量的完整检查点触发面很宽（工具、纸张、橡皮、翻页、文字提交、5 分钟周期等），每次都会重新编码整本笔记并解码校验一次墨迹（PERF-01）。
   - 默认设置下 PDF 原件以内联方式写进每个完整检查点（`shareLocalPDF` 默认为 false），单个 PDF 上限 128 MB（PERF-02）。
   - 若干同步保存点在 **主线程** 上阻塞等待写入队列（录音结束、云端同步保存、离开画板、打开笔记时绑定回执）（PERF-03、PERF-12）。
3. **未发现可证明的数据丢失类问题，本线不作 P0 判定。** 性能问题如果放大，会以卡顿、耗电和内存峰值的形式出现，而非数据损坏。
4. **仓库没有任何原生性能门禁。** XCTest 中没有覆盖画布、笔迹、保存的 `measure` 用例；`docs/testing.md` 中的渲染性能测试只针对网页。应用内的 `FrameMonitor`（设置里的“性能采样”，默认关闭）是现成的测量基础，但目前只能人工使用（PERF-16）。
5. **“自研与 PencilKit 重复”的问题有限。** 实时出墨、预测、压感由 PencilKit 完成，这是正确选择。但 `PencilTrace` 另起一套采样管线，`InkModel` 是 `canvas.ts` 的 Swift 移植，二者与 PencilKit 的几何存在双份数据（PERF-15）。这部分建议“收窄”，不建议删除，因为“按住 0.45 s 的 knot 检测”和形状拟合确实依赖原始采样。

---

## 1. 编辑器实际架构（源码确认）

### 1.1 组件关系图

```mermaid
flowchart TB
  subgraph SwiftUI层
    WD[WritingDesk / DeskControls<br/>@ObservedObject board]
    NC[NoteControls<br/>滚动条 onReceive viewportChanges]
    IC[CanvasInkControlState<br/>@Observable 仅 UI 边沿信号]
  end

  subgraph MainActor_控制器
    CC[CanvasController<br/>ObservableObject, 23 个 @Published<br/>+30 个 extension 文件, 929 行主文件]
    AS[CanvasAutosave<br/>debounce 450ms / 上限 2s]
    PI[CanvasPencilInput<br/>observedDrawing / originalInk]
    RS[CanvasRenderState<br/>hosts / PDF tiles / 题卡]
    OG[objectGesture<br/>非发布的 moving 预览]
  end

  subgraph UIKit_PencilKit
    PKC[PKCanvasView<br/>实时出墨、预测、撤销栈]
    PT[PencilTrace : UIGestureRecognizer<br/>原生采样 + estimate 修正]
    PCur[PencilCursor / UIPencilInteraction]
    SV[UIScrollView<br/>缩放与平移 → positionObjects]
    OBJ[objects 层<br/>每个可见 BoardBlock 一个 UIHostingController]
    PDFT[PDFPageTile : UIImageView<br/>每个可见 PDF 页一个]
  end

  subgraph 后台
    W[CanvasSaveSequence.writer<br/>串行 DispatchQueue]
    BS[BoardStore<br/>64 把 NSLock 门]
    RAST[DocumentRasterizer actor]
    LWS[LocalWorkScheduler<br/>准入门, 无轮询]
  end

  subgraph 磁盘
    F1[(Notebook.mwpk 检查点)]
    F2[(.ink 增量后缀 ≤128 笔)]
    F3[(.previous.0/1 + 硬链接)]
    F4[(History/ 自动快照, 300s 节流)]
  end

  WD --> CC
  NC --> CC
  CC --- AS
  CC --- PI
  CC --- RS
  CC --- OG
  CC <--> PKC
  PKC --> PT
  PT -->|onUpdate / onEnd| CC
  SV --> CC
  CC --> OBJ
  CC --> PDFT
  PDFT --> RAST
  PDFT --> LWS
  AS -->|writeSnapshot 冻结值| W
  W --> BS
  BS --> F1
  BS --> F2
  BS --> F3
  BS --> F4
  CC -->|save() 同步| W
```

### 1.2 数据所有权（源码确认）

| 数据 | 所有者 | 读写者 | 备注 |
| --- | --- | --- | --- |
| 实时墨迹 | `PKCanvasView.drawing`（PencilKit） | 控制器经 `canvas.drawing` 读取 | 控制器不复制墨迹，只保存 `observedDrawing` 作为“上次看到的快照” |
| 去原色映射 | `pencilInput.originalInk`（深色纸） | `canonicalInk` | 每次安装/保存都可能 O(N) 遍历，见 PERF-14 |
| 对象列表 `blocks` | `CanvasController.blocks`（@Published） | 控制器、SwiftUI | 拖动中不写这里，而写 `objectGesture.preview` |
| 撤销 | `UndoManager`，`levelsOfUndo = 100`（`CanvasController.swift:27`） | 控制器 | 墨迹撤销保存的是 `PKDrawing` 值，见 PERF-04 |
| 持久化 | `CanvasSaveSequence.writer` + `BoardStore` 收据 | 写入队列 | 收据在写入队列上 bind/读取，锁只保护收据本身 |
| 视口 | `canvas.contentOffset/zoomScale` | `positionObjects` | 每帧调用一次 |

### 1.3 一笔书写的实际数据流

```mermaid
sequenceDiagram
  autonumber
  participant P as Apple Pencil
  participant UK as UIKit 触摸派发
  participant PT as PencilTrace (主线程)
  participant PK as PKCanvasView (PencilKit)
  participant CC as CanvasController (主线程)
  participant AS as CanvasAutosave
  participant WQ as 写入队列 (串行)
  participant BS as BoardStore
  participant D as 磁盘

  P->>UK: touchesBegan/Moved（含 coalesced）
  UK->>PK: 原生出墨与预测（PencilKit 自渲染）
  UK->>PT: 同一批触摸（手势识别器）
  PT->>PT: capture：逐点 InkSample 追加 StrokeTrace（每次 touchesMoved）
  PT-->>CC: onUpdate(StrokeTrace)（每次 touchesMoved，DeviceEvents 守卫）
  Note over CC: 仅用于 knot 检测、形状拟合、套索（不改墨迹）
  P-->>PK: 抬笔
  PK-->>CC: canvasViewDrawingDidChange → captureNativeChanges
  CC->>CC: hasUnreportedInk（observedDrawing != canvas.drawing，整幅比较）
  CC->>CC: settlePageInk（分页时，桥接整数组 strokes）
  CC->>CC: changed(incremental: mayAppend)
  Note over CC: mayAppend 仅在 pen/marker 且笔数增加时为真，否则整本检查点
  CC->>AS: pendingScope += scope；debounce Task（450ms，首次脏起最多 2s）
  AS->>CC: writeSnapshot（主线程：再次 captureNativeChanges，冻结 Board 值）
  CC->>WQ: async 闭包（捕获值）
  WQ->>BS: cumulativeSuffix → hasPrefix 全量校验（O(N)，写入队列上）
  alt 增量（≤128 笔且通过校验）
    WQ->>BS: saveInkSuffix：encode ≤128 笔 + 原子写 .ink
  else 完整检查点
    WQ->>BS: saveRevision：dataRepresentation(全部墨迹) + PKDrawing(data:) 再解码校验 + plist 编码（含内联 PDF）
    BS->>D: 大于 1 MB 时临时文件 + rename；前一版本移入 .previous 槽
    BS->>D: archiveAutosave（300s 节流，硬链接到 History/）
  end
  WQ-->>CC: 主线程回调 saved()（publishStatus .saved、Ledger 发布）
```

要点：
- 书写期间 PencilKit 自渲染，控制器不在每个采样点做重活，这一点是正确的（`CanvasInkInput.swift:19-22` 的注释明确说明了这一意图）。
- 真正的保存成本集中在“抬笔后”的 `captureNativeChanges` 和写入队列上的检查点。

---

## 2. 性能发现清单

严重程度：P0–P3。证据标签见每条。涉及行号均以 `2e6f564` 为准。

### PERF-01 — 完整检查点的触发面过宽，每次都重编码整本笔记

- **严重程度：P1**　**证据：源码确认；成本未测**
- **模块**：Canvas / Storage 保存
- **位置**：
  - 默认参数即为整本：`Canvas/CanvasSaving.swift:104-105`（`incremental: Bool = false`、`scope: .all`）。
  - 非增量时清空基线：`CanvasSaving.swift:113-116`。
  - 基线过期（300 s）后视口保存也变成整本：`CanvasSaving.swift:195`。
  - 橡皮、套索、撤销、文字等在 `captureNativeChanges` 中都会落入整本路径：`Canvas/CanvasInkInput.swift:388-390`（`mayAppend` 仅对 pen/marker 为真）。
  - 纸张与工具变化也会整本保存：`Canvas/CanvasController.swift:188`（paper didSet）、`:190`（tools didSet）。
  - 文字提交：`Canvas/CanvasTextEditing.swift:459`、`:469`。
  - 页面操作：`Canvas/CanvasPages.swift:207`、`:237`、`:263`。
  - 持续 PDF 翻页：见 PERF-06。
- **根因**：增量路径只覆盖“笔尖连续追加”，其他所有编辑都退化为整本编码。这在正确性上保守，但在性能上是把所有例外都付整本代价。
- **整本检查点的实际工作**（`Storage/BoardArchive.swift:160-190`、`Storage/BoardStore.swift:219-285`）：
  1. `board.drawing.dataRepresentation()` 编码全部墨迹（`BoardArchive.swift:183`）。
  2. `PKDrawing(data:)` 再完整解码一次做校验（`BoardArchive.swift:186-190`，`validateInk: baseline != nil`）。
  3. 整个文件 plist 编码，包含内联 PDF 字节（见 PERF-02）。
  4. 大于 1 MB 时写临时文件并 `rename`，并把前一版本硬链接进 `.previous` 槽（`BoardStore.swift:240-285`）。
  5. 自动历史每 300 s 硬链接一份（`BoardStore.swift:326-352`）。
- **对学生的影响**：长时间写完一页后擦掉一笔、调一次颜色、换一下纸张，都会触发一次完整重写，发热和耗电会随笔记体量增长。
- **触发条件**：大笔记（万级笔画或带大 PDF）上做以上任一操作。
- **推荐方案**：
  1. 先对完整检查点做分类统计（仪器化 `BoardSignposts`，见第 6 节），确认哪些触发占主导。
  2. 只对“可表达为局部改动”的操作（单笔擦除、单对象文字提交、纸张切换）引入增量或对象级 journal。橡皮擦除可以表示为“删除槽位”，这与 `InkSlotEdit.remove` 已有的模型一致（`CanvasInkInput.swift:262-281`）。
  3. 页面操作和纸张切换保持整本，但降低触发频率（合并 debounce）。
- **替代方案**：保持现状，仅把整本检查点移到更低优先级，不改语义。这是低风险但收益有限。
- **预期收益**：待测。应以“每种操作的写入字节数与主线程时长”为指标决定优先级。
- **实施成本**：中。涉及 journal 格式，需要兼容旧版本（`docs/compatibility.md`）。
- **回归风险**：高。撤销、重开、冲突检测都依赖检查点身份。必须由存储与撤销两类测试覆盖。
- **验收标准**：对同一组操作，整本检查点次数下降，写入字节数下降，重开后墨迹、撤销和冲突检测结果与旧版本逐项一致。

### PERF-02 — 默认设置下 PDF 原件被内联进每个完整检查点

- **严重程度：P1**　**证据：源码确认；字节数与内存峰值未测**
- **位置**：
  - `shareLocalPDF` 默认为 false：`Settings/SettingsScreen.swift:96`；读取默认值：`Storage/BoardStore.swift:207`、`:212`、`:194`。
  - 只有 `sharedRoot` 存在且开关打开时才外置：`Storage/BoardArchive.swift:170-180`。未开启时 `blocks[i].data` 保持原样，随 plist 一起编码。
  - 单个 PDF 上限 128 MB：`Documents/DocsImport.swift:125`。
- **根因**：内联是默认路径，“外置共享”是可选项。内联意味着每次完整检查点都要把全部 PDF 字节再写一遍，并在 plist 编码中同时持有 `Data` 与编码缓冲。
- **影响**：
  - 写入量：与 PERF-01 叠加。一次完整检查点的写入字节 ≈ 墨迹 + 全部 PDF 字节。
  - 内存峰值：plist 编码过程中同时存在源 `Data` 和输出缓冲，峰值会超过单个 PDF 的大小（推断，需 Allocations 验证）。在 iPad 内存压力下可能触发系统回收。
  - 磁盘：`.previous` 槽与 `History/` 硬链接各自保留一份完整检查点，历史总量受 256 MB 限制（`BoardStore.swift:340-345`），这是有界的，但上限本身已经很高。
- **需要注意的反证**：文件面板声明“PDF 用于交作业，可编辑备份用于恢复”（`docs/testing.md` 的 iPad 手工步骤），说明内联可能是有意的备份语义选择。**因此这里不建议直接改默认值**，而应先由产品与存储线确认：备份是否必须自包含。
- **推荐方案**：把“PDF 原件 + 墨迹”的存储拆开。原件用内容寻址的共享文件（代码中已有 `storeShared`，`BoardArchive.swift:51-69`），检查点只保存引用。这需要一次兼容性迁移，并保证旧版本仍能读取内联文件。
- **替代方案**：保持内联，但只在 PDF 或墨迹真正变化时才重写（PDF 字节不变则复用上一版本的文件引用）。这一方案不需要改格式，可先做。
- **预期收益**：待测。
- **回归风险**：高。涉及备份、导出、旧版本兼容。
- **验收标准**：内联与外置两种模式下，同一笔记的重开结果、导出 PDF、恢复副本一致；整本检查点的写入字节在只改墨迹时不再包含 PDF 字节。

### PERF-03 — 同步保存在主线程阻塞等待写入队列

- **严重程度：P1**　**证据：源码确认；卡顿时长未测**
- **位置**：
  - `save()` 在主线程读取 `scene`（会触发 `canonicalInk`，见 PERF-04/14），再 `writer.sync`：`Canvas/CanvasSaving.swift:354-366`、`:378-385`。
  - 调用方：
    - 录音结束的每个片段保存：`Storage/RecordingSession.swift:729`。这是用户可感知的卡顿风险，因为录音结束时用户正在看音频界面。
    - 云端同步的保存回调：`App/DeskLifecycle.swift:163`。
    - 离开画板：`Canvas/DeskActions.swift:82`。
    - 失败后的重试按钮：`Canvas/DeskStatus.swift:20`（用户触发，可接受）。
- **根因**：同步保存的设计目标是“切换笔记前必须成功”（注释见 `CanvasSaving.swift:354-365`）。该目标是合理的，但实现让主线程承担了整本编码和写入的时长，并且还要等待写入队列里排在前面的异步保存完成（队列可能正忙于一次大 PDF 的完整检查点）。
- **额外的一处**：打开笔记时 `CanvasAutosave.bind` 也在主线程 `writer.sync`：`Canvas/CanvasSaving.swift:51-54`，由 `installOpenedBoard` 调用（`Canvas/CanvasController.swift:538` 起）。
- **影响**：主线程停顿 = 书写/翻页/录音界面冻结。对录音场景影响最明显。
- **推荐方案**：
  1. 录音片段保存改为异步：先把片段写入草稿（`retireDraft` 已有草稿机制），主线程只等待草稿落盘，整本检查点交给写入队列。
  2. 云端同步的保存回调改为异步等待写入回执，而不是同步返回布尔值（`configureSync` 的 `save` 闭包签名需要调整，属于跨模块改动）。
  3. `bind` 不必 `sync`：收据变更可用 `async` 排队，因为调用方在 bind 之后并不立即读取它（需要确认，见待验证）。
- **替代方案**：保持同步，但只在“切换笔记”这一个入口保留同步语义。
- **预期收益**：待测。应以主线程最长阻塞时长（Hitches / Time Profiler）为指标。
- **回归风险**：中高。切换笔记的“先保存再切换”语义和冲突检测必须保留。
- **验收标准**：录音结束、同步保存、打开笔记三个场景下，主线程单次阻塞时长 P95 有可测下降；切换笔记的数据完整性测试全部通过。

### PERF-04 — `drawing` 访问器对非分页笔记总是复制整幅墨迹

- **严重程度：P2**　**证据：源码确认（调用链与前提已确认）；成本与内存影响未测**
- **位置**：
  - `var drawing: PKDrawing { nativeDrawing }`：`Canvas/CanvasController.swift:144`。
  - `nativeDrawing` 在 `origin != .zero` 时调用 `drawing.transformed(using:)`，对全部笔画做平移：`Canvas/CanvasInkInput.swift:129-136`。
  - 非分页笔记的 `inkOrigin` 默认为 `(49152, 49152)`，且只有分页才置零：`CanvasController.swift:59`、`:564-566`。因此非分页笔记每次访问 `drawing` 都会触发一次 O(N) 复制。
  - 调用点包括撤销登记的前值 `commitInk`（`CanvasController.swift:748`）、套索变换前值（`:699`）、追加墨迹（`:729`）、同步保存的 `scene`（`:260`，主线程，见 PERF-03）、深色纸切换（`CanvasInkInput.swift:214`）。
- **撤销放大**：`commitInk` 把 `previous` 放进 `UndoManager`（`CanvasController.swift:748-756`），`levelsOfUndo = 100`（`:27`）。每个 `transformed` 的结果是一套新的 `PKStroke` 对象，因此 100 步撤销可能各自持有一整份笔画对象（推断，需 Allocations 验证）。
- **与书写热路径的关系**：实时书写和擦除走 PencilKit 原生路径，并使用原始的 `canvas.drawing`（`CanvasInkInput.swift:369-376`），不经过这个访问器。因此它主要影响套索、对象编辑、追加和同步保存，而不是逐笔书写。
- **推荐方案**：
  1. 区分“原始坐标墨迹”与“画布坐标墨迹”两种读取，让撤销记录和保存都使用调用方真正需要的那一种，避免默认复制。
  2. 若必须转换，把平移存为元数据（或在保存时转换），不要在每次撤销登记时转换全部笔画。
- **替代方案**：保留现状，只把 `scene` 从主线程移出。
- **预期收益**：待测。
- **回归风险**：中。原点与撤销的坐标语义必须与 `docs/compatibility.md` 和存储测试一致。
- **验收标准**：在 5000 笔非分页笔记上做 20 次套索移动，`transformed` 调用次数降为 0 或与笔画数无关；撤销结果不变。

### PERF-05 — 每次抬笔都做整幅比较与整数组桥接

- **严重程度：P2**　**证据：源码确认；成本未测（PKDrawing 相等比较的实际实现未知）**
- **位置**：
  - `hasUnreportedInk` 为 `observedDrawing != canvas.drawing`：`Canvas/CanvasController.swift:145`。它在 `captureNativeChanges` 中被调用（`CanvasInkInput.swift:369-372`），而该函数在抬笔、工具开始/结束、保存、导航中多次进入。
  - 分页笔记：`settlePageInk` 每次都取 `canvas.drawing.strokes` 整数组，并对尾部笔画做 `renderBounds` 判断：`Canvas/CanvasPages.swift:216-245`。
  - `observedDrawing.strokes.count` 与 `canvas.drawing.strokes.count` 也是每次都桥接整数组（`CanvasInkInput.swift:370`、`:381`）。
- **未知点**：`PKDrawing` 的 `==` 是否会序列化或逐笔比较，源码无法判断。这是本条的关键待验证点。
- **影响**：每次抬笔的主线程成本随笔画数线性增长。普通笔记影响小，万笔级笔记上可能变成可感知的抬笔延迟（推断）。
- **推荐方案**：用 PencilKit 的变更通知本身作为“有变化”的依据，避免整幅比较；或只比较笔画计数与最后一笔的标识。
- **替代方案**：先用 Instruments 量化，若占比低则不改。
- **预期收益**：待测。
- **回归风险**：中。“未报告墨迹”是撤销、重载、冲突判断的依据，不能简单省略。
- **验收标准**：在 1k / 5k / 10k 笔的合成笔记上，抬笔到 `changed` 的主线程耗时随笔画数的斜率下降；全部墨迹与撤销测试通过。

### PERF-06 — 持续 PDF 翻页每跨一页就是一次完整检查点（确认 #325）

- **严重程度：P2**　**证据：源码确认（已在 `2e6f564` 复核，行号与 Issue #325 所引旧基线不同）**
- **位置**：
  - 停止滚动后调用：`Canvas/CanvasViewport.swift:225-229`。
  - `trackPDFPage` 只改阅读页码却调用 `changed()`，默认即整本：`Canvas/CanvasDocuments.swift:6-12`。
  - 完整检查点由 `CanvasSaving.swift:113-116` 决定。
- **与 PERF-02 叠加**：如果讲义是内联 PDF，每次跨页写入 = 整本 PDF 字节再写一遍。
- **判定**：#325 的描述与源码一致。它不是逐帧问题，而是每次跨页停止时一次。严重程度维持 P2，但在内联 PDF 的情况下，影响会上升为 P1 级的能耗问题。
- **推荐方案**：阅读页码改为“视口元数据”，走 `viewportOnly` 增量路径，并同时写入附件页码（需要增量格式支持页码字段，或新增一个小型的阅读位置记录）。
- **替代方案**：仅把它的 `changed()` 调整为“延后合并”，使连续翻页只触发一次检查点。风险低，但收益受限。
- **预期收益**：待测。
- **回归风险**：中。阅读位置必须在冷启动后准确恢复（#325 的验收标准也这样要求）。
- **验收标准**：连续翻 30 页并停止，写入次数由 30 次降为个位数，冷启动后页码正确。

### PERF-07 — 平移与缩放期间的视口保存造成状态抖动，长时间平移会周期性整本保存

- **严重程度：P2**　**证据：源码确认；频率与成本未测**
- **位置**：
  - 每次 `changed()` 在首次从 `.saved` 转入时发布 `.pending`：`Canvas/CanvasSaving.swift:118-123`；保存完成后发布 `.saved`：`:160`。`status` 为 `@Published`（`CanvasController.swift:155`）。
  - 平移/缩放的视口保存走 `changed(incremental: true, viewportOnly: true)`：`Canvas/CanvasViewport.swift:118`、`:134`、`:144`。
  - 视口保存在基线有效时只写 journal（`CanvasSaving.swift:207-216`），但基线在 300 s 后被清空（`:195`），于是**持续平移超过 5 分钟会退化为整本检查点**。
  - `zoomPercent` 为 `@Published`（`CanvasController.swift:156`），每个整数百分比变化都会通知所有 `@ObservedObject` 视图（`Canvas/CanvasViewport.swift:219-220`）。
- **影响**：翻阅长讲义时，工具栏等观察者会随保存周期性重绘；超过 5 分钟后还会有一次整本写入。
- **推荐方案**：
  1. 视口基线过期不应强制整本，而应只刷新基线（前提是墨迹未变，这一点可由 `contentRevision` 证明，见 `CanvasSaving.swift:210`）。
  2. `status` 的 `.pending` 只在用户可见的状态条上需要，可用独立的可观察对象承载，避免整个控制器失效。
- **替代方案**：保持现状。
- **预期收益**：待测。
- **回归风险**：中。基线语义与冲突检测相关。
- **验收标准**：连续平移 10 分钟，整本检查点次数为 0（墨迹未变时），状态条变化次数可由测试计数。

### PERF-08 — SwiftUI 观察粒度：整个控制器作为 `ObservableObject` 被观察，滚动时逐帧更新覆盖层

- **严重程度：P2**　**证据：源码确认；SwiftUI 重算次数未测**
- **位置**：
  - `CanvasController` 有 23 个 `@Published`（`Canvas/CanvasController.swift:45-248` 范围内）。
  - 多个视图以 `@ObservedObject var board: CanvasController` 观察整个控制器：`Canvas/DeskControls.swift:370`、`Canvas/NoteControls.swift:127`、`Canvas/FocusOffer.swift:6`、`Settings/SettingsScreen.swift:61`、`Ink/BrushPalette.swift:4`、`Ink/GraphStudio.swift:180`。
  - 滚动条覆盖层每帧接收 `viewportChanges` 并写入 `@State viewport`：`Canvas/NoteControls.swift:95-117`，发送端在 `Canvas/CanvasRendering.swift:110`，每次 `positionObjects` 都会调用。
- **已有的正确先例**（应推广而非另起炉灶）：
  - 墨迹相关的 UI 边沿信号放在独立的 `@Observable` 对象中，并明确写出“不得让视图订阅每个回调”：`Canvas/CanvasInkInput.swift:19-22`、`:24-74`。
  - 对象拖动预览不发布，而是放在 `objectGesture` 中：`Canvas/CanvasGestures.swift:14-27`。
  - 帧率徽标单独观察 `FrameMonitor`：`Canvas/DeskControls.swift:407-418`。
- **判定**：先例已经存在，但控制器本身的 `@Published` 仍然通过整体对象被观察，因此“先例的覆盖范围”不完整。
- **推荐方案**：把 `@Published` 按观察者拆分到小型可观察对象（工具栏状态、保存状态、页面状态、视口），让滚动帧只影响滚动条覆盖层。
- **替代方案**：仅把 `NoteControls` 的 `viewport` 改为 `Equatable` 去重，成本最低，可先做。
- **预期收益**：待测（Instruments → SwiftUI 模板统计 body 次数）。
- **回归风险**：低到中。属于纯视图层改动，但会触及很多文件。
- **验收标准**：平移时工具栏 body 计数为 0；滚动条覆盖层计数与滚动帧数同量级。

### PERF-09 — PDF 栅格器 actor：整文件 SHA256 与串行化

- **严重程度：P2**　**证据：源码确认；Data 相等的实际成本未知**
- **位置**：
  - 栅格器是单个全局 actor：`Documents/DocsRender.swift:714-726`。所有 PDF 页的渲染都要排队进入它。
  - `PDFRasterCache.Source(block:bytes:)` 对完整 PDF 字节做 SHA256：`Documents/DocsRender.swift:620-628`。
  - 冷路径调用：`DocsRender.swift:781`，`cached?.source ?? PDFRasterCache.Source(...)`。虽然结果会缓存到 `OpenFile.source`，但首次渲染会在 actor 内对整文件做哈希。
  - 每次调用都用 `$0.bytes == bytes` 在 `documents` 中线性查找：`DocsRender.swift:778`。
  - 文档解析 `Documents.document(bytes)` 也在 actor 内执行：`DocsRender.swift:786-790`（推断，需要核对该行）。
- **影响**：首次打开大 PDF 时，邻页与可见页渲染互相阻塞；128 MB 的哈希在设备上需要可观的 CPU 时间（推断，待测）。
- **推荐方案**：
  1. 用 `block.id + 修订标识`（例如 `journalFiles` 或内容摘要在导入时计算一次并存入 `BoardBlock`）代替运行时对整文件哈希。
  2. 把文档解析与单页栅格拆开，允许可见页优先，邻页在另一条队列上执行。
- **替代方案**：仅把 SHA256 移到导入时，并在 `BoardBlock` 增加一个可选摘要字段（需要兼容字段）。
- **预期收益**：待测。
- **回归风险**：中。缓存键变化会影响缓存命中与旧文件兼容。
- **验收标准**：首次渲染大 PDF 第一页的 actor 占用时长可测下降；缓存命中率不变。

### PERF-10 — 每帧对每个可见 PDF 页做 `Data` 比较

- **严重程度：P2（待验证后可能降为 P3）**　**证据：源码确认；成本未知**
- **位置**：
  - `CanvasPDFPages.position` 对每个可见 PDF 项、每个可见页调用 `tile.render`：`Canvas/CanvasPDFPages.swift:29-72`。该调用随 `positionObjects` 在每个滚动帧发生。
  - `PDFPageTile.render` 中：`sameSource = source == file.data`、`ink != pageInk`：`Documents/DocsRender.swift:881-887`。
- **不确定点**：Swift `Data` 的 `==` 在两个引用同一存储时是否会短路。若会，成本可忽略；若不会，则每帧是 O(文件大小) 的 memcmp。
- **推荐方案**：`render` 先比较廉价的修订标识（同 PERF-09 的摘要），再决定是否做字节比较。
- **预期收益**：待测。
- **回归风险**：低。
- **验收标准**：用 Time Profiler 在 60 MB PDF 上滚动，`Data.==` 占帧时间的比例可测；改后下降或确认可忽略。

### PERF-11 — 前台后台轮询以 15–30 s 周期唤醒，且含网络请求

- **严重程度：P2**　**证据：源码确认（周期已确认）；网络与耗电未测；是否每次都发请求待验证**
- **位置**：
  - 备份监控：`Sync/CloudAccount.swift:679`（30 s）。其内部有 `feedIsFresh` 跳过判断（`:682`），因此在变更流新鲜时不会发请求。
  - 书架同步循环：`Sync/CloudAccount.swift:711`（20 s）。`syncShelf()` 在 `applicationState == .active` 时每个周期调用（`:704-705`），**源码中未看到与变更流新鲜度的跳过判断**（待验证：`syncShelf` 内部是否有等价的廉价短路）。
  - 偏好同步循环：`Sync/CloudAccount.swift:901`（15 s），`syncPreferences` 内部有 `feedIsFresh` 判断（`:912`）。
- **影响**：只要应用在前台且已登录，就存在每 15–20 s 的唤醒。唤醒本身代价很小，但若每次都打网络，会阻止网络与基带进入低功耗状态（推断）。
- **推荐方案**：统一为“变更流驱动 + 指数退避的兜底轮询”，与备份监控一致。
- **替代方案**：保持周期，但在低电量模式或热状态受限时延长周期（`LocalWorkScheduler` 已有这类状态，可复用）。
- **预期收益**：待测（需要 Energy Log 或 MetricKit 数据）。
- **回归风险**：中。与同步的一致性相关，应与同步审计线协调。
- **验收标准**：前台空闲 10 分钟，网络请求次数可由仪器计数并显著下降，同步结果不变。

### PERF-12 — 打开笔记时主线程绑定收据会阻塞于写入队列

- 已并入 PERF-03。此处单列是因为它发生在“打开”路径，用户感知最强。
- **位置**：`Canvas/CanvasSaving.swift:51-54`，由 `Canvas/CanvasController.swift:538` 起的 `installOpenedBoard` 调用。
- **推荐**：见 PERF-03。

### PERF-13 — 书架缩略图：每次缓存未命中都解码整本墨迹

- **严重程度：P2**　**证据：源码确认；书架滚动成本未测**
- **位置**：
  - 缓存：`App/ShelfThumbnail.swift:19-23`，`countLimit = 32`，`totalCostLimit = 6 MB`。
  - 投影读取墨迹字节：`App/ShelfThumbnail.swift:146-149` 的 `Header.strokes: Data`，基线上限 32 MB（`:142`）。
  - 目录变化事件会让**所有可见格子**递增同一个 `revision`，再各自做 `BoardFileVersion` 的 stat：`App/ShelfThumbnail.swift:59-93`。
- **判定**：投影设计本身是好的（只读、不触发迁移，见 `:139-141`）。问题在于缓存容量偏小，而 `revision` 是全局广播。
- **推荐方案**：按单本笔记的版本号做失效，而不是按整个目录；缓存容量依据设备内存动态设定。
- **替代方案**：保持现状，仅在书架滚动测试中验证。
- **预期收益**：待测。
- **回归风险**：低。
- **验收标准**：100 本笔记的书架滚动中，缩略图解码次数与可见格子数同量级，而非与目录事件次数相乘。

### PERF-14 — 深色纸的原色映射在安装与保存时对全部笔画做 O(N) 遍历

- **严重程度：P2（深色纸用户）/ P3（其他）**　**证据：源码确认；成本未测**
- **位置**：
  - `displayDrawing`：对全部笔画构造 `AppearanceKey`、计数歧义键、再逐笔做颜色转换：`Canvas/CanvasInkInput.swift:153-174`。
  - `canonicalInk`：对全部笔画再做一次字典查找与 `inkHex` 比较：`CanvasInkInput.swift:133-146`，在写入队列上对每个完整检查点执行（`Canvas/CanvasSaving.swift:213-215`、`:221`）。
  - 深色纸切换会整体重新安装：`CanvasInkInput.swift:203-219`。
- **已有的正确设计**：映射只在 `darkPaper` 且颜色确实被替换时才启用，并且保存在写入队列完成（不在主线程）。
- **推荐方案**：把映射结果缓存在 `AppearanceKey` 上，只对变化的笔画重算；或把颜色映射改为“显示层”属性，而不改变墨迹数据。
- **替代方案**：保持现状，仅在深色纸 + 万笔级笔记上做专项测量。
- **预期收益**：待测。
- **回归风险**：中。颜色还原与旧笔迹兼容相关（`docs/compatibility.md`）。
- **验收标准**：深色纸、1 万笔画笔记上切换纸张和保存的主线程时长可测下降；颜色与旧版本逐像素一致（由现有 PencilTests 覆盖的部分）。

### PERF-15 — 自研采样管线与 PencilKit 重复（收窄，不删除）

- **严重程度：P2（架构）**　**证据：源码确认；收益未测**
- **位置**：
  - `PencilTrace` 是一个手势识别器，对每个 `touchesMoved` 的合并触摸追加 `InkSample`，并通过 `onUpdate` 把整个 `StrokeTrace` 交给控制器：`Ink/PencilTrace.swift:63-133`。
  - 同一批几何在 PencilKit 中还有一份完整的 `PKStroke`。`PencilTrace` 的注释明确说它只做“被动的真实/合并采样和估计属性修正”（`:4`）。
  - `InkModel.swift:29-31` 注明是 `canvas.ts` 与 `ink.ts` 的 Swift 移植，用于笔尖模型、光标、形状拟合。
- **判定**：
  - 保留：`StrokeAssist` 的“按住 0.45 s 出现 knot”需要在笔画进行中读取原始采样，PencilKit 的 drawing 回调太晚（抬笔后才有）。形状拟合同理。这些是合理的、不能靠 PencilKit 替代的需求。
  - 收窄：`onUpdate` 每次 `touchesMoved` 都上抛整个 `StrokeTrace`，而控制器只在 knot/形状需要时才使用它。可以只在 `observesNativeKnot` 或 `shapeAssist` 开启时才发送，减少每点的闭包派发与 `DeviceEvents.record` 调用（`CanvasController.swift:404-406`）。
  - 待验证：`InkModel` 中的 `Cursor` / `Nib` 与 PencilKit 的悬停预览是否重复。`CanvasInkInput.swift` 已经使用 `UIPencilInteraction.prefersHoverToolPreview`，而 `PencilCursor` 仍用 `CAShapeLayer` 自绘笔尖。
- **推荐方案**：按需启用 `onUpdate`；把悬停笔尖的自绘与 PencilKit 工具预览做一次对照实验，再决定是否删除自绘。
- **替代方案**：不改，只文档化两套几何的分工。
- **预期收益**：待测（Time Profiler 中 `touchesMoved` 的占比）。
- **回归风险**：中。knot 与形状依赖采样时序。
- **验收标准**：写字时 `touchesMoved` 主线程占比可测下降；knot 与形状测试（`InkModelTests`、`PencilTests`）全部通过。

### PERF-16 — 原生没有性能门禁，也没有可重复的性能基准

- **严重程度：P2（流程）**　**证据：源码与仓库文档确认**
- **位置**：
  - XCTest 中仅有两处 `measure` 字样，且都与性能无关（`ios/MilesWriteTests/InkModelTests.swift:187` 是断言，`ios/MilesWrite/Canvas/BlockLayer.swift`、`CanvasTextEditing.swift` 为 `measure(in:)` 文本测量）。全仓库没有 `XCTMetric` 或 `measure {}` 用例。
  - `docs/testing.md` 的渲染性能用例（`tests/render/render-performance.mjs`）只针对网页。
  - `ios/README.md` 与 `docs/ios-test-audit.md` 明确写出“未经实机验收，不能声称性能”。
  - 可用的基础设施：
    - `FrameMonitor`（`Canvas/Paper.swift:300` 起）记录帧间隔、输入耗时、P95，并可导出到 `DeviceReport`（`Settings/DeviceReport.swift:23-38`）。默认关闭（`App/WritingDesk.swift:46`）。
    - `BoardSignposts`（`App/LocalWorkScheduler.swift:9-18`）为保存、准备快照、变化同步记录 Instruments 区间，并且只使用类别名称，不含笔记标识。
    - `lastSnapshotMS`（`CanvasSaving.swift:49`、`:99`）保存了最近一次准备与写入耗时。
- **影响**：本报告中所有性能判断都无法被回归测试捕获。
- **推荐方案**：见第 6 节的基准设计。先建立基线，再对 PERF-01/03/04/06 做改动。
- **验收标准**：在真机上对固定合成笔记运行第 6 节的脚本，结果以 JSON 形式归档，并能在两个提交之间比较。

### PERF-17 — 每个滚动帧的集合分配与整幅可见性计算

- **严重程度：P3**　**证据：源码确认；影响很可能很小**
- **位置**：`Canvas/CanvasRendering.swift:99-118`：每帧构造 `visibleItems` 数组、`Set(ids)`，并且对 `Set(rendering.hosts.keys).union(...)` 做集合并。
- **推荐**：只在可见集合变化时才重算卸载列表。
- **优先级**：低。应先由 Time Profiler 确认占比。

### PERF-18 — 每个可见对象一个 `UIHostingController`

- **严重程度：P2（待测）**　**证据：源码确认；内存与 SwiftUI 开销未测**
- **位置**：`Canvas/CanvasRendering.swift:217-232`（`mount`）。每个可见的 `BoardBlock` 都有独立的 `UIHostingController<BlockLayer>` 与子视图；`BlockLayer` 本身是一个 SwiftUI 视图（`Canvas/BlockLayer.swift:3-33`）。
- **判定**：可见对象数量通常较小，因此大多数情况下可以接受。但在大量文字框或图片的笔记上，每个宿主的 SwiftUI 树与内存成本会累加（推断）。
- **推荐**：待测后决定。若测得成本显著，可考虑对纯文字对象使用轻量 `UIView` 绘制，但这是较大改动，不建议在没有数据时启动。
- **预期收益**：待测。

### PERF-19 — 图形对象在主线程光栅化并在 SwiftUI 更新中执行

- **严重程度：P3（未深入）**　**证据：源码确认**
- **位置**：`Canvas/BlockLayer.swift:38-74` 的 `BoardGraphImage.Surface.display`，在 `updateUIView` 中调用 `GraphDrawing.preview(scale:)`（`Ink/GraphDrawing.swift:356-361`），同步渲染位图。`source != graph` 为深比较（`BlockLayer.swift:50`）。
- **判定**：仅在图形变化时重绘，设计可接受。但它位于 SwiftUI 更新路径上，若某次更新连带多个图形，会在主线程串行渲染。本线未覆盖 `Ink/Graph*` 的算法细节，此条为未完成的线索。

---

## 3. 按模块的判断（保留 / 局部优化 / 重新组织 / 深度重构 / 完全重写）

| 模块 | 判断 | 理由 |
| --- | --- | --- |
| PencilKit 实时书写与预测（`CanvasInkInput`、PencilKit 委托） | **保留** | 使用 Apple 原生能力，符合产品原则 5。问题只在抬笔后的整比较（PERF-05）。 |
| 保存事务（`CanvasSaving`、`BoardStore`、`BoardArchive`、`Board.swift`） | **局部优化** | 事务语义、收据、串行队列、回滚槽都是精心设计的，不应重写。应只改触发频率（PERF-01/06/07）、同步阻塞（PERF-03）和 PDF 存储策略（PERF-02，需产品与存储共同决定）。 |
| 控制器组织（`CanvasController` + 30 个 extension） | **重新组织** | 929 行主文件加 30 个扩展文件，状态依赖分散，难以推理。建议把“保存、墨迹输入、对象渲染、视口、历史”提取为拥有自身状态的小对象，但**不改变调用语义**。这是长期可维护性问题，不是当前性能瓶颈，不宜作为第一阶段。 |
| 视图观察层（`@Published` 与 `ObservableObject`） | **局部优化** | 已有先例（`CanvasInkControlState`、`objectGesture`），应推广（PERF-08）。 |
| 对象渲染（`BlockLayer` + `UIHostingController` 每对象） | **待测后决定** | 大多数笔记可以接受（PERF-18）。 |
| PDF 显示与栅格（`PDFPageTile`、`DocumentRasterizer`、`PDFRasterCache`） | **局部优化** | 策略（可见优先、邻页限流、LRU、按需释放）是好的；问题在键的计算与 actor 串行化（PERF-09/10）。 |
| 本地准入调度（`LocalWorkScheduler`） | **保留** | 设计明确，无轮询，无 sleep 循环，只在状态变化时唤醒。 |
| 书架缩略图（`ShelfThumbnail`、`ShelfCheckpoint`） | **局部优化** | 只读投影的设计正确，缓存与广播需要收窄（PERF-13）。 |
| 墨迹采样（`PencilTrace`、`InkModel`） | **收窄** | 合理需求与重复几何并存，应按需启用与对照实验（PERF-15）。不建议删除。 |
| 网格索引（`InkGrid`、`CanvasSpatialIndex`） | **保留** | 有界、防御恶意文件（`InkTiles.swift:3-4` 注释），阈值明确（`CanvasRendering.swift:61`）。 |
| 云端轮询（`CloudAccount` 的 15–30 s 循环） | **局部优化** | 应与同步线协调统一（PERF-11）。 |
| 整个画布重写 | **不推荐** | 当前没有证据表明必须重写。PencilKit + 串行写入 + 增量 journal 的组合已经是正确的骨架。 |

---

## 4. 值得优先实施的性能优化（排序）

按“收益 × 证据强度 ÷ 风险”排序。收益均待测。

1. **PERF-03：去除主线程同步阻塞**（录音结束、同步保存、打开）。用户可感知，风险中等，改动范围可控。
2. **PERF-01：减少非必要的完整检查点**，先对触发来源做仪器统计，再选择 1–2 个高频操作（橡皮、纸张切换）做局部化。
3. **PERF-06：连续 PDF 翻页改为视口元数据**（同时解决 #325）。
4. **PERF-02：PDF 原件的存储策略**。需要先由产品确认“备份是否自包含”，再决定是否改默认值。这是本报告中唯一需要产品决策的性能项。
5. **PERF-04：非分页笔记的 `drawing` 访问器复制**。
6. **PERF-08 中的 `NoteControls` 去重**（最低成本的一步）。
7. **PERF-09/10：PDF 键的计算**。
8. 其余 P2/P3 在第 6 节基准中确认占比后再排期。

---

## 5. 最值得重新设计的交互（性能视角）

- **连续 PDF 翻页**：当前每跨一页就是一次整本保存，并且与内联 PDF 叠加。更合理的设计是把阅读位置当作视口元数据，与缩放平移同等对待。这同时是 UX 上“阅读位置可靠恢复”的前提。
- **录音结束**：当前同步保存会阻塞主线程。更合理的设计是录音草稿立即落盘（已有草稿机制），整本保存异步完成，界面只显示“已保存草稿”。
- **滚动条覆盖层**：应只随滚动位置更新，不随整个控制器更新。

---

## 6. 可重复的性能基准设计

### 6.1 合成笔记（只用合成数据）

| 编号 | 构成 | 用途 |
| --- | --- | --- |
| S | 单页，200 笔，无 PDF | 基线 |
| M | 10 页，2000 笔，1 个 5 MB PDF（20 页） | 日常笔记 |
| L | 50 页，10 000 笔，1 个 60 MB PDF（120 页），若干对象 | 一个学期的讲义 |
| XL | 同 L，PDF 为 128 MB | 上限压力 |
| D | 同 M，深色纸 | 深色纸路径（PERF-14） |

生成方式：在 DEBUG 构建中通过已有的测试夹具（`ios/MilesWriteTests/Support`）生成确定性的笔画与 PDF，不包含任何真实资料。

### 6.2 场景

| 场景 | 步骤 | 主要指标 |
| --- | --- | --- |
| W1 持续书写 | 笔尖连续写 10 分钟，每分钟约 60 笔，停顿随机 | 每笔抬笔到 `changed` 的主线程时长；`Autosave` 区间；帧间隔 |
| W2 擦除 | 对 M 与 L 各擦 50 笔 | 整本检查点次数与字节；`Prepare autosave` 时长 |
| P1 连续翻页 | 连续 PDF，翻 30 页，每次停止 | 写入次数与字节；`trackPDFPage` 主线程时长；PDF 栅格首次耗时 |
| N1 平移缩放 | 平移 60 s，双指缩放 20 次 | 帧间隔 P50/P95/P99；`zoomPercent` 与工具栏 body 次数；整本检查点次数 |
| O1 打开 | 冷启动后打开 S / M / L | 打开到首帧；`installOpenedBoard` 主线程时长 |
| C1 切换笔记 | 在 M 与 L 之间切换 10 次 | 同步保存的主线程阻塞时长 |
| R1 录音结束 | 录音 1 分钟，结束后保存 | 主线程阻塞时长（PERF-03） |
| T1 书架 | 100 本笔记，滚动书架 | 缩略图解码次数；内存峰值 |
| D1 深色纸 | D 笔记，写 1000 笔后切换纸张 | 原色映射耗时（PERF-14） |

每个场景重复 5 次，记录中位数与 P95，并区分冷启动与热运行。

### 6.3 指标与工具

- **帧与卡顿**：应用内 `FrameMonitor`（`Canvas/Paper.swift`）的帧间隔和 P95；Instruments 的 Hitches / Animation Hitches 模板。
- **主线程阻塞**：Time Profiler 中主线程占比；`BoardSignposts` 的 `Prepare autosave`、`Autosave` 区间。
- **写入量**：在 DEBUG 构建中给 `BoardStore` 的写入路径加计数（仅统计字节数，不记录路径或内容）；或用 `fs_usage` 观察（需要专用测试设备）。
- **内存**：Allocations 的峰值与常驻增长；`os_proc_available_memory` 的最低值。
- **能耗**：Xcode Energy Log；MetricKit 的 `MXCPUMetric`（需要真机长时运行）。
- **SwiftUI 重算**：Instruments 的 SwiftUI 模板（body 计数）。

### 6.4 必须使用真机的部分

模拟器无法验证：Apple Pencil 的真实延迟、压感与手掌拒绝、120 Hz 的帧稳定性、能耗与发热。真机验证方案：

1. 设备：至少一台 120 Hz iPad Pro（M 系列）与一台较旧的 A 系列 iPad（内存更小，代表低端用户）。
2. 系统：记录 iPadOS 版本与低电量模式状态。
3. 每个场景在两台设备上各运行 5 次，连接电源与不连接电源分别记录一组。
4. 使用真实 Apple Pencil 书写，不使用模拟输入。
5. 报告必须包含：机型、系统、Xcode 版本、提交 SHA、场景编号、原始 JSON、未覆盖的情况。
6. 没有真机数据时，报告中只能写“待测”。

### 6.5 自动化的边界

PencilKit 的真实笔迹无法通过 XCUITest 生成。可行的自动化是：用合成笔画直接写入 `PKDrawing` 并调用控制器接口（这会绕过 PencilTrace，因此只能覆盖保存与布局路径），以及用 Hitch 与计数器做回归门禁。真正的书写延迟仍需真机。

---

## 7. 值得保留的设计与实现

1. **PencilKit 负责实时出墨与预测**（`CanvasInkInput.swift:19-22` 的注释），这是正确的系统能力复用。
2. **串行写入队列 + 收据 CAS**（`CanvasSaving.swift:5-21`、`BoardStore.swift:64-70`、`:170-180`）：所有写入在一个队列上排序，锁只保护收据。这是数据完整性与性能的良好折中。
3. **防抖保存且有上限**（`CanvasSaving.swift:126`）：450 ms 防抖，首次脏起最多 2 s，避免无限推迟。
4. **增量 journal 有界**（`Board.swift:78-84`、`BoardArchive.swift:257-258`）：最多 128 笔，超出即转为检查点。
5. **对象拖动预览不发布**（`CanvasGestures.swift:14-27`）：拖动时只改预览，结束时才提交。
6. **墨迹 UI 信号与控制器分离**（`CanvasInkInput.swift:19-74`）。
7. **网格与空间索引有界、防御恶意输入**（`InkTiles.swift:3-49`、`CanvasRendering.swift:61-83`）。
8. **PDF 可见页优先，邻页预取受准入控制**（`CanvasPDFPages.swift:29-72`、`LocalWorkScheduler.swift`、`ios/RESOURCE-GOVERNOR.md`）。该文档也诚实地声明“没有实测百分比”。
9. **分页打开使用只读投影**（`Storage/PagedOpening.swift`、`Canvas/CanvasController.swift:626-660`）：预览与完整加载分离，并有重试预算。
10. **书架缩略图使用只读投影**（`App/ShelfThumbnail.swift:139-141`）：不触发迁移，不读取录音。
11. **帧监测默认关闭，且只在开启时才启动 CADisplayLink**（`Canvas/Paper.swift:486-520`、`App/WritingDesk.swift:46`）。空闲时会自动停止（`Paper.swift:486-500` 的 `idleTask`）。
12. **热状态与低电量感知**（`Canvas/Paper.swift:517-525`、`App/LocalWorkScheduler.swift:93-126`）。
13. **Signpost 只记录类别**（`App/LocalWorkScheduler.swift:7-8` 注释）。
14. **`DeviceEvents` 仅在状态变化时写入**（`Settings/DeviceReport.swift:14-19`）。

---

## 8. 未覆盖范围

- **未运行任何构建、测试或测量**，所有结论均为静态推断或源码确认。
- **未审计**：
  - OCR 与本机搜索（`Search/`、`NoteOCR/`）的执行成本与线程模型（仅在 LocalWorkScheduler 层面涉及）。
  - `Ink/Graph*`、`MathGraph` 的算法细节（PERF-19 仅作线索）。
  - 录音采集与语音识别（`Storage/Recording*.swift`）的音频线程与能耗（仅涉及 PERF-03 的保存调用）。
  - `Journal/`、`Assistant/` 的性能。
  - `Sync/` 的内部协议成本（PERF-11 只涉及轮询周期）。
  - `compat/previous/` 的旧网页副本（不属于原生性能范围）。
  - 网页端 WebGPU 渲染（`docs/gpu-rendering.md`）。
- **无法在本环境完成**：真机 Apple Pencil 延迟、120 Hz 帧稳定性、压感、手掌拒绝、能耗与发热、内存压力下的系统行为。
- **仍待核实的关键假设**（按重要性）：
  1. `PKDrawing.==` 的实际成本（PERF-05）。
  2. `PKDrawing.transformed(using:)` 与 `.strokes` 桥接的实际成本与内存占用（PERF-04、PERF-05）。
  3. `Data.==` 在同一存储上是否短路（PERF-10）。
  4. `syncShelf()` 在无变化时是否真的发起网络请求（PERF-11）。
  5. `CanvasAutosave.bind` 的同步是否真的需要（PERF-12）。
  6. 内联 PDF 的编码峰值内存（PERF-02）。
  7. `BlockLayer` 每宿主的内存成本（PERF-18）。

---

## 9. 文档与 Issue 复核（本线相关）

| 来源 | 结论 | 本线判断 |
| --- | --- | --- |
| Issue #325 | 连续 PDF 跨页触发整本保存 | **确认**（PERF-06）。行号已随主线变化，描述准确。 |
| Issue #377 | 深色纸移除笔迹时重复原色还原 | **确认方向**。`canonicalInk` 与 `displayDrawing` 的 O(N) 成立（PERF-14），但 Issue 所述的“两次读取”在本线中被 PERF-04 更一般的访问器问题覆盖。 |
| Issue #384 | 返回书架时视频不暂停 | **不在本线范围**（UX/媒体），未复核。 |
| Issue #390 | 关闭手写搜索后自动索引仍继续 | **不在本线范围**（搜索），未复核。 |
| Issue #400 | 隐藏画布仍启动邻页渲染 | **与 PERF-09/10 相关**。`PDFPageTile` 的邻页准入在 `LocalWorkScheduler` 中，本线未发现 Issue 所述的“隐藏后仍启动”的直接证据，标为待验证。 |
| `ios/RESOURCE-GOVERNOR.md` | 声明没有实测数据，并列出真机验收 | **诚实**。本线认同其“待测”立场。 |
| `docs/testing.md` | 声称覆盖渲染性能 | **仅限网页**。原生无对应门禁（PERF-16）。 |
| `ios/CHUNK-STORAGE-LAB.md` | 分块存储实验 | 代码为 `NotebookChunkLab`，仅在 DEBUG 且带启动参数时启用（`App/DeskLifecycle.swift:76-80`、`Storage/NotebookChunkLab.swift:17`）。不构成生产性能问题，但会增加代码体量（交给 06 线）。 |

---

## 10. 自我反证

- **PERF-03 可能被高估**：若 `save()` 在录音结束时通常是“已保存”状态（`guard status != .saved` 提前返回，见 `CanvasSaving.swift:358-361`），则主线程阻塞很少发生。这需要用录音场景实测确认。
- **PERF-02 不应贸然改默认**：内联 PDF 很可能是有意的备份语义。改动前必须由产品确认。
- **PERF-01 的触发面可能被高估**：大多数非增量触发（如纸张、工具）是低频操作，单次代价可能可以接受。只有统计证明它们在真实使用中高频时，才值得改。
- **PERF-05 可能完全无害**：若 `PKDrawing ==` 很快（例如比较了内部引用），这条就应当降级或撤销。
- **PERF-15 不应被当作“删除自研”**：knot 与形状依赖原始采样，删除会破坏功能。
- **全部数字都没有测量**，因此不能给出任何优先级的“收益”百分比。

---

## 11. 下一步（供协调者决定，不由本线执行）

1. 在专用测试设备上运行第 6 节的 S/M/L 基线，只采集数据，不改代码。
2. 对 PERF-01/03/06 做写入次数与主线程阻塞的仪器化（仅 DEBUG，不进入发布）。
3. 产品决策：PERF-02 的“备份是否自包含”。
4. 与同步线协调 PERF-11；与存储线协调 PERF-01/02/03。
