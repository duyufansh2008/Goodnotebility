# Large paged notebooks: an opening window, not a second writer

The ordinary editing view can display the saved page before it has decoded the whole writable board. This is deliberately a reversible first stage. For validation, enable the application defaults launch argument `-PagedNotebookOpeningWindow YES`; it is off in normal installations. No new settings or editing gestures are required. Save an eligible large paged note once, close it and reopen. Older archives and disabled installations still go through the ordinary load path.

**What happens.** On a full local checkpoint, select the current sheet (by the saved centre) and at most its two neighbours. The optional private key inside that same checkpoint records ordered sheet UUIDs, bounded PencilKit ink and the ordinal/ID of each matching block. PDFs and other block data are not copied into that key. On open, read only those block entries and selected shared PDFs, then paint a non-editable surface in the saved viewport. A single off-main loader subsequently calls the existing full loader, including journal handling. Ink, undo, search/open commands and save are not admitted on the partial board. The scratch renderer is released when the authoritative board takes over, on failure or when the controller is dismantled. A new controller has its own epoch.

**Eligibility/fallback.** Local notebook only, 24–1,024 real sheets, at most 32,768 candidate strokes/2,048 objects; capture at most 384 local strokes/8,192 points/16 blocks, 768 KiB encoded ink and 2 MiB selected media. Text, simple images and single-leaf PDFs are eligible; never pretend an unsupported, cross-sheet, annotated or over-budget region is an empty page. The last eight hint slots in preferences contain only path/owner hashes, checkpoint IDs and file metadata. Only an exact owner, base inode/time/size, matching checkpoint UUID and absent `.ink` suffix admit a projection. A corrupt hint, unsupported archive, changed source, unapplied journal or plain whiteboard never becomes writable from a projection. Manually generated portable `.mwpk` exports contain all entries and omit the projection. No new content cache survives deletion of the notebook.

**What this does not change.** This is not full page streaming while writing: once editing begins, PencilKit, undo, export and sync still receive a complete notebook. Editing one page can still cause a complete checkpoint; unused pages in that writable board are not evicted. Existing suffix journaling stays authoritative. The local checkpoint pays a bounded indexing/ink serialization cost on eligible full saves. Page-first opening can improve time to readable content; neither that improvement nor peak memory has been measured here.

**Validation for a Mac/iPad.** Exercise a notebook of 30+ sheets with per-page text, strokes, a PDF and an image. Reopen near a middle sheet; compare its first paint with the eventual canvas at several zooms and appearances. Check close/reopen, account change, missing shared PDF, memory pressure, interrupted saves and an obsolete or replaced suffix. Confirm a zero-length or corrupt optional key cannot cause data loss; reorder pages and export/undo after complete admission; compare all original object/stroke IDs and page content. Measure first non-empty frame, time to accepted input, peak RSS and full-save duration against the flag-off version before any rollout.

Uses Apple's [PKDrawing](https://developer.apple.com/documentation/pencilkit/pkdrawing-swift.struct) serialization and [PropertyListDecoder](https://developer.apple.com/documentation/foundation/propertylistdecoder) for the immutable source.


## Not ready for a writable, default-on rollout

This PR is incomplete for full writable paging. Do **not** enable its launch default or publish it as a memory/energy improvement. The staging surface is not an editing model.

| Release prerequisite | Current coupling / failure to prevent | Required acceptance evidence |
| --- | --- | --- |
| Authoritative page storage | A local v4/v5 file has a single native `strokes` payload and optional per-stroke `solidIndices`; legacy readers and `restore(previous:)` understand that checkpoint plus its coupled `.ink` suffix. A preview key cannot reproduce unknown fields. | Durable root keyed by stable sheet IDs; immutable payloads, original global draw order and group membership; per-page write-ahead recovery. Stage beside the legacy archive, verify a complete reader/compatibility export including opaque data, then atomically select root. Leave unsupported formats untouched. Interrupt on both sides of root replacement and reopen/rollback. |
| Page-local edit and undo contract | Native PencilKit undo can refer to an old complete PKDrawing; `commitInk`, focused editing, compound block/ink edits, `editPages` and lasso all use global ordering or indices. A visible subset must never become their whole model. | Bind edits/undo to a document generation, sheet ID and ordered stroke identity. Pin active contact, in-flight operation and undo dependencies before eviction. Exercise native eraser splitting, grouped lasso with page reorder, two-page undo/redo after eviction, dark ink and reserved sheet promotion. |
| Complete snapshot access outside the editor | Autosave captures native ink directly. Export, sync, reference, previous-checkpoint recovery, history and cloud consumers assume a complete `Board` or whole file. | Separate writable page delta from complete read/export. No writer can pass a window to an old snapshot API. Automatically reject stale epochs; explicit full export/backup must reconstruct all pages, PDF/recording associations, unknown data and original ordering. Compare normalized portable exports before and after edits on one page. |
| Real runtime validation | The Linux Foundation contract checks cannot execute PKCanvasView, native UndoManager registrations, PDFKit, Pencil or OS memory pressure. | XCTest on simulator plus a physical iPad: long note, rapid large scrolls, cold open, first pen contact, memory pressure, account switch, kill/restart, compare saved/offscreen ink and full export, verify first input latency/RSS with and without paging. |

A threshold or a DEBUG/Release switch alone cannot satisfy these prerequisites. No partial object should be enabled as the source of a canonical save while they are outstanding.


### Dry-run migration admission (no new on-disk format)

The existing SQLite chunk lab already proves a transaction, attachment hashing and three-version retention. Its v1 ink refs are **global runs by stroke ordinal**; changing that format in place or enabling the cache as a writer would let the lab's garbage collector discard live editable data. Do not fork a third storage implementation here. The new read-only `inspectPortablePageOwnership` preflight instead identifies the additional information a future authoritative layout needs: ordered stable sheet UUIDs plus complete ordered source ranks per sheet. In a one-time, byte-bounded scan of a self-contained v4 file, it refuses unknown top-level/nested keys, changed native ink bytes after a round trip, cross-sheet geometry, ambiguous or cross-sheet groups, the virtual trailing sheet, nontrivial attachment types, shared asset/checkpoint roots and other versions. An unknown, different, unsupported or not-yet-proved file remains on the original editor/storage path; refusal is not corruption. The scanner must never be fed bytes reserialized from an already decoded Board or from a changed/live-journal revision.

A subsequent production writer should extend the same SQLite content-addressing and transaction approach with an **explicit new authoritative schema** keyed by stable sheet ID and page-local object/stroke identity, with separate retention/owner binding from disposable lab caches. Stage the untouched original until every original rank, byte payload and complete legacy export is revalidated. A commit should atomically check the expected revision, publish a new manifest and modify only changed page keys; undo refers to stable identities and retained blobs, never the dry-run ranks. Export must pin one revision, resolve every page, validate total ranks and emit the same portable representation, omitting only private checkpoint metadata. The implementation in this draft verifies eligibility and rank ordering only; it does not install the SQLite schema, extract writable chunks or wire the new editor, and it does not make any legacy notebook use a new format.

### 版本事务、页面驻留和整本回读（仅临时副本）

`PagedRevisionStage` 复用 #101 的 SQLite 连接、内容寻址、完整回滚日志和同步提交，不新增数据库引擎，也不把影子缓存当成权威存档。它只接受临时目录下 UUID 目录的独立副本，书籍与工作区共同决定命名空间。未连接正式版文件、自动保存或编辑器。

- 只接纳通过原生墨迹字节及完整元数据无损预检的自包含 v4 文件。根保存有序页 UUID、对象和笔迹的全局序号、分组及不可变内容键。任何一页不能无损还原，就回滚整个事务；共享资源 v5、未知字段、跨页几何及其他不支持的笔记仍走完整编辑器。
- 提交先独占写事务，再比较工作区、版本序号与内容回执。合并多页新增墨迹时按输入事件顺序分配全局序号，只写受影响页面和新根；提交前会读取冷页以验证整本仍可导出，**并非全程只读三页**。没有安全证明的橡皮拆笔、跨页移动、套索不走追加路径。
- 页面窗口只读当前页和最多两个相邻页，总编码内容上限 4 MiB；超额或损坏回报失败，而非伪装成空白。调用方替换窗口后不会由事务层继续持有旧窗口。携版本回执可读取完整笔记，撤销/重做原语以新序号恢复指定历史根；跨作用域或过期写者不能覆盖其他版本。临时阶段最多保留 1,024 次事务，达到上限拒绝写入，不清理仍被引用的撤销数据。
- `python3 ios/ci/test_paged_stage_sql.py`：用正式后端的 SQLite 语句和合成字节，在写页之前、写页之后、插入新根后、提交之后强制终止独立子进程，重开数据库并检查内容、旧根、未引用数据以及过期提交。它不执行 Swift 或 PencilKit。三个新增的 Apple XCTest 覆盖窗口、跨页笔序、工作区、完整导出、单调撤销及原生画布准入，尚未运行。

**放行条件仍未满足**：编辑器未把这条临时链路当作可写源；未接入单个 PKCanvasView 的首笔及离页提交、原生橡皮/套索/撤销、冷页逐出时的交互保护，也未切换历史/备份/同步。必须先在苹果运行时验证上述场景和杀进程重开，并证明真实笔记完整性、首笔延迟与内存，再考虑启用。不得仅凭 SQLite 测试放行。

### 原生画布准入不等于真实编辑器切换

只有 Debug 才能构建临时事务和 `PagedNativeInkGate`，没有正式版配置开关。临时根拒绝符号链接。准入桥不设置画布、不操作 UndoManager，也不保存数据；仅在编辑已结束后比较同一 PKCanvasView、页 UUID、版本和旧原生笔迹的完整前缀。在有界窗口内仅接受追加；擦笔导致笔迹减少、等长改色或重排、套索移动、旧回调，以及来自另一张画布的结果都不能变成追加。拒绝时不改画面，不写存储。真实用户的笔记仍使用现有完整编辑器。

要把它接到真实书写，至少还要：（1）唯一画布的页局部/全局坐标转换、手笔接触期间固定页和版本；（2）橡皮、套索、调页等操作**在原生手势开始前**进入完整编辑，或给分裂/移动的笔迹建立稳定身份和跨页事务；不能编辑后简单重载让用户失去未保存的笔迹；（3）在离页、锁定与换空间时排空或隔离挂起写入，UndoManager 按保留下来的版本跨页恢复；（4）所有导出、同步、历史、附件与旧文件回退只能读取同一完整版本，不能把三页窗口当作整本。

若日后另行允许，先运行以下原生用例（这里只记录命令，并未运行）：

```sh
cd ios
xcodebuild test -project MilesWrite.xcodeproj -scheme MilesWrite -configuration Debug \
  -destination "platform=iOS,id=$IPAD_UDID" -parallel-testing-enabled NO \
  -only-testing:MilesWriteTests/BoardTests/testPagedStageColdWindowPinnedExportsAndMonotonicUndo \
  -only-testing:MilesWriteTests/BoardTests/testPagedStageAtomicInkAppendKeepsInterleavedRanksAndRejectsWrongSheet \
  -only-testing:MilesWriteTests/BoardTests/testPagedNativeSurfaceRejectsEraseAndLateEventsWithoutDiscardingInk
```

这条命令在可运行测试的已配置信任设备上构建测试宿主，不发布应用。若已有**同一提交、相同目标平台**的测试产物，可改用 `xcodebuild test-without-building -xctestrun "$EXACT_XCTESTRUN"`，保留目标和三项测试选择。第一项确认临时库和整本回读、旧/异空间版本拒绝；第二项确认多个页尾的笔迹追加保序及边界拒绝；第三项使用真实 PKCanvasView 的合成 drawing，确认拒绝破坏性变化而不误存。即使三项全过，也不能证明真实手势、撤销注册、坐标、进程退出恢复、原笔记备份或能耗。发布门槛还包括完成上述四条接线，在脱敏副本上实际跨页擦除、移动/撤销/重做、杀进程恢复与多格式整本对照，并在 iPad 检查首笔和峰值内存。

### 第二轮隔离接线：手势、撤销和原件锚定

- **手势**：调试探针 `PagedCanvasGestureGate` 只在未挂载且它自己拥有 PencilKit 原生手势识别器时绑定一次。坐标先按滚动视图的实际缩放换回画板单位，拒绝相邻页和空隙；冻结后不打断当前 Pencil 接触，但阻止下一笔。收到结束通知并不表示笔迹已经稳定；推迟到有可验证的完整原生笔迹才提供追加候选。橡皮、套索、原生撤销、自身不拥有识别器和跨页笔迹不提交，保留现有画面交给完整编辑路径处理。旧的只读预览遇到屏幕能看到未驻留实页（例如旋转、分屏时），等待整本，绝不把冷页画成空白页。
- **还原**：读取三页的 `Window` 与 `CompleteArchive` 是不同类型；导出历史需明确回执，声称导出当前版本时必须匹配当前回执。恢复只打开已存在的临时库，在同一 SQLite 快照中核验第一次写入的原始笔记摘要和完整冷页；锁定、未找到、原件已换或冷页损坏时不生成恢复候选。启动时允许 SQLite 恢复已有数据库写到一半的日志，但不创建缺失库，不改原始笔记。仍未给生产版安装新数据库或路由导出、备份、同步。
- **跨页撤销**：调试协调器将窗口加载票据、页标识、历史和确切磁盘回执绑在同一会话。写入成功才登记撤销；撤销和重做生成新的修订，不使过期页面或旧回执复活。原生完整编辑器继续使用自己的撤销管理器。整个调试流程尚未在真实编辑器挂载，不能宣称已支持原生橡皮、套索跨页。
- **证据**：`PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover -s ios/ci -p 'test_paged_stage*.py'` 的 12 项 SQLite 合成测试覆盖终止时机、真实热日志、读快照和并发写入、损坏/缺失冷页和原件锚变化。追加独立 XCTest 源码覆盖画布冻结、冷页与历史撤销、原件逐字节不变、共享资源 v5 继续走完整路径。源码不等于已运行，不能代替手势、真实 Pencil 延迟和正式存储接线验证。

### 打开期间遇到同步的新版本

普通打开与分页预览都先核实读取前后的主文件与后缀回执；准备安装完整画布时再核实一次。读盘期间有新版本只会触发整本重读，不会变成「文件损坏」。一个打开请求最多读三次；第一次同步读取碰到争用，后续放到后台。只对版本冲突重试，保持同一个工作区、笔记身份与打开序列；锁定、换账号或退出会取消，任何迟到结果都不安装。稳定版本的文件缺失、解码失败或损坏仍有原错误。连续争用后显示「笔记正在更新，请重新读取」，不提供向旧备份回滚的按钮，也不消耗尚未处理的导入目标。

`PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover -s ios/ci -p 'test_paged*.py'`：12 项 SQLite 实验加 6 项有界状态模型和源代码约束通过。新增 `testOpeningSnapshotSeparatesRevisionChangeFromStableCorruptOrMissingData` 原生 XCTest 源码，未执行；运行时仍需验证真实的同步写入、打开竞态、工作区切换和 UIKit 呈现。

### 从临时原生画布交给完整编辑器前的证明

仍仅 Debug，未接入正式编辑器。冻结后如果确定没有开始写，或者某次原生接触结束并留下可提交追加，才发放临时交接证据。证据绑定同一原生视图、页与旧版本，记录稳定墨迹原始字节。有追加时必须等到同一独立临时库的新提交，再在一个只读 SQLite 快照中读回**当前完整归档与当前页**，缺失或损坏的冷页也会拒绝。原画布的字节与回读字节均要匹配，就是当前工作区相同且没有迟到修改的证明；只凭结束回调、定时器或旧归档不能释放画布。不同临时目录的同书同账号副本不能共享回执。

显式取消会转为「保留原画布，等待完整接管」，并不声称没写过，也不卸载；如果还没收到最后一笔，仍等原生事件。此层不会实际重新挂载画布、改画面、清除撤销或写生产数据。将来宿主仍要同步接管原视图、在完整路径重核回执和所有权，首先验证 PencilKit 真机取消、丢焦点、锁定、延迟提交和快速切页。当前保留每次写入后的整本回读，未声称 CPU、能耗或实时延迟达标。

新增 4 项非编译交接状态模型/源约束检查，与已有项共 22 项；相应原生测试源覆盖错误的临时库/旧版本、取消与迟到笔迹、整本回读后核对冻结视图，未执行。

### 同一读集复用与既有原生命令验收

| 消费方 | 仍然必须证明的内容 |
| --- | --- |
| `stage` / `appendInk` | 写事务中的候选根能重建全本，原有非活动页、分组与全局笔序仍可读；在提交前验证。 |
| `restore` | 被选择的历史根有完整冷页可恢复；写事务内校验，然后产生新回执，不重复使用旧序号。 |
| `completeArchive` / `currentArchive` / `recover` | 各在自己的只读快照检查确切（历史或当前）版本及冷页；重启后还核对独立原件摘要。 |
| `completeHandoff` | 保留提交后的**新鲜**只读全本检查。活动页从这次唯一的全本遍历借用：同一个经过哈希校验、用于恢复笔序的原生 drawing，不再单独读取活动页或解码一次根。对活动页 4 MiB 的上限、整本预算和冷页哈希均保留。 |

没有缓存成功证明：即使回执没变，同一数据库的冷页也可能刚刚被破坏。新增的原生故障用例先成功交接检查，再把同一个冷页块替换为同长度错误数据；活跃窗口仍可读，但新的整本交接必须失败。另有隔离临时副本用例把通过验证的整本字节交给**现有** `CanvasController`，执行产品原来的调页命令、`UndoManager` 撤销/重做和正常保存，核对冷页、笔迹全局排序、原件逐字节不变和工作区未开放时不写入。没有挂到正式编辑器，也未执行这些 Apple 测试；当前 22 项 SQLite/源码与状态检查不替代这些用例。

最窄运行门槛：在可用的 Apple 测试宿主上只运行 `BoardTests/testCompleteHandoffRejectsColdPayloadChangedAtTheSameReceipt` 与 `BoardTests/testVerifiedCompleteHandoffUsesExistingNativePageCommandAndUndoOnACopy`；再在一台支持 Pencil 的 iPad 上实际交替做取消接触与迟到落笔、跨页擦除/套索、锁定和强制退出后重开。旧系统兼容先在最低支持运行时跑上述两个临时副本用例。手势回调顺序、是否在交接时掉笔、真机首笔和内存，不能从静态源码验证。未满足前不安装正式可写分页，不去掉提交后的冷页检查。

### Apple Debug 验证后保留原档的只读交接

[iPad 模拟器验证](https://github.com/duyufansh2008/Goodnotebility/actions/runs/50247217170) 显示，Xcode 27.1 / iPadOS 27.2 上两个合成 v4 文件的元数据和纸页归属不变，但 PencilKit 首次解码后重新编码均增加 22 字节；空画布与两笔墨迹都重现。[独立规范化夹具](https://github.com/duyufansh2008/Goodnotebility/actions/runs/50249644625) 通过了再次读写的原生字节、公开笔迹字段和元数据预检；两项依然在拆页后重建整本的严格校验被拒绝。不能把「现有画板可呈现」等同「分片后保证原样写回」。

因此不改变严格可写准入。独立 Debug 临时库在明确选择只读路径时，可把完整原档保存在绑定修订来源的独立哈希块。第一次读、每次窗口访问及整本交接都重新验证全页、原始绝对笔序、所有公开原生笔迹字段、非笔迹元数据与原档字节；即便当前页健康，冷块缺失或损坏也会拒绝。只读版本不会提升为可写，不可追加墨迹或用于暂存撤销，静态保护覆盖原生写探针绑定。交接得到的是未改写原始完整归档，既有编辑器测试只编辑由它建立的独立完整副本。两项测试的结果仅能证明异常归档拒绝与只读交接，不证明正式分页原地写入、真实 Pencil、锁定、进程恢复或能耗。
