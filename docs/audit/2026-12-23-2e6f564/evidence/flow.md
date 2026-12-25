# 完整学生使用场景与文档/录音/备份链路审计（flow 线）

基线：main@2e6f564fce4ed88f3f224c7fcbb8cf37a3b333b2（只读静态阅读，未编译、未运行、未安装依赖，未改仓库任何文件）。
证据标签：
- 【确认】已由源码和完整调用链确认（未运行）
- 【推演】源码推演，尚未在设备/模拟器运行
- 【未核对】本轮未深入，不能判断

## 一、场景矩阵

| # | 场景 | 关键步骤与代码 | 能否完成用户目标 | 证据 | 缺口 |
|---|---|---|---|---|---|
| 1 | 首次打开，无账号写第一笔 | 书架首次教程卡 `Settings/SettingsTutorial.swift:118-145`；隐私说明与教程共用一张卡 | 能进入书架，但「知道了」会同时撤掉教程入口 | 【确认】 | FLOW-05 |
| 2 | 上课前打开昨天笔记继续写 | `App/HomeView.swift` 最近排序、`BoardStore.load` | 【未核对】 | — | 需单独设备验证打开耗时 |
| 3 | 导入老师 PDF 并批注 | 单页直接插入或选插页（`Documents/DeskImport.swift:56-72,250-262`）；批注 `Documents/ReaderMarkupSave.swift` 先写草稿再提交 | 批注可写、草稿有保护 | 【确认】 | 旋转页导出错位（FLOW-01） |
| 4 | 老师快速翻页并记录 | `Storage/PagedOpeningLoader.swift`、`Canvas/CanvasPDFPages.swift` | 【未核对】 | — | 需要真机 |
| 5 | 书写/擦除/缩放/套索/文字切换 | — | 【未核对】超出本线范围 | — | 归其他线 |
| 6 | 参考资料与当前笔记并排 | `Documents/ReferenceWindow.swift`、`App/NotebookReference.swift` | 【未核对】 | — | — |
| 7 | 一整节课：录音、翻页、自动保存 | 录音 5s/45s 分段写 m4a（`Storage/Recording.swift:285-300`）；每 10 秒 `checkpoint`（`RecordingSession.swift` meter 回调）；`saveForInactivity` | 录音基本可连续；但切后台即暂停 | 【确认】 | FLOW-03 |
| 8 | 录音中锁屏、切 App、意外退出 | `App/WritingDesk.swift:145-150` 非 active 时 `voice.interrupt()`；`Info.plist:7` 仅声明 `processing` 后台模式；草稿在 `anchor.interrupted-<UUID>` 中保留，再次打开时 `recover()` | 数据大体可找回（至多约 10 秒未写 checkpoint）；**录音在锁屏期间不会继续** | 【确认】 | FLOW-03（产品决策） |
| 9 | 课后手写搜索返回原页 | `Search/SearchView.swift`、`Search/SearchIndex.swift` | 【未核对】；Issue #397 的原描述未在本轮复核 | — | — |
| 10 | 圈题、错题、复习 | `Assistant/QuestionBoard.swift`、`QuestionLedger.swift` | 【未核对】；Issue #357 未复核 | — | — |
| 11 | AI 助教写回笔记 | `Assistant/AssistantPanel.swift` | 【未核对】；Issue #355 未复核 | — | — |
| 12 | 导出带批注讲义并分享 | 整本：`App/DeskPDFExport`/`Documents/DeskPDFExport.swift` 按页光栅化笔迹（`Canvas/NotePages.swift:306-345,444`）；单附件按笔迹特征写出 Ink 或 Stamp 注释（`Documents/DocsRender.swift:514-610`） | 能生成 PDF；旋转页的单附件批注位置可能错误；整本笔迹为位图 | 【确认】代码路径；【推演】错位结果 | FLOW-01、FLOW-02 |
| 13 | 导出离线课堂 HTML | `Storage/ClassroomExport.swift`（单文件 HTML，音频 base64 分块写入，cancellation 检查）；`Documents/DeskSharing.swift:74-110` 有 `ownsDeskWork` 守卫 | 能完成；返回书架后的迟到分享（Issue #379）在主线已有守卫 | 【确认】守卫；【推演】未实测 | 见 #379 核对 |
| 14 | 无网络继续学习 | 本机存储与本机搜索 | 【未核对】本线未专门跟踪 | — | — |
| 15 | 备份、恢复、换设备、同步冲突 | `Storage/NotebookBackup.swift:78-100`：`withoutOverwriting` 与 `moveItem`（不覆盖已有文件，ENOSPC 时清理 staging 目录）；读取经 `CoordinatedImportSnapshot` | 备份写入安全；恢复为新副本路径需确认；云同步未在本线 | 【确认】写入路径 | 未核对冲突解决 |
| 16 | 存储不足、保存失败、误删恢复 | 保存 ENOSPC 映射为 `.space`（`Canvas/CanvasSaving.swift:81`）；`Storage/BoardStore.swift` 双代 `.previous` 恢复 + 原子 `rename`；录音 ENOSPC 只回传系统原始描述（FLOW-07） | 保存失败有明确分类；录音失败文案不友好 | 【确认】 | FLOW-07 |

补充场景：
- 录音中切换到另一本笔记：FLOW-04。
- 录音中把笔记切到书架：`Canvas/DeskCanvas.swift:48-55` 调用 `voice.leave()` → `finish()` 提交录段，草稿保留。
- 整本 PDF 与讲义的插页/页序：FLOW-08（Issue #378 的残留路径）。

## 二、问题项

### FLOW-01  P1  带 /Rotate 的 PDF 单附件批注导出位置错误
- 证据状态：【确认】源码逻辑；【推演】实际错位形态，需要旋转夹具验证。未运行。
- 所属模块：Documents / 导出
- 位置：
  - `ios/MilesWrite/Documents/DocsRender.swift:514-520`（`addAnnotations` 的变换）
  - `ios/MilesWrite/Documents/DocsImport.swift:411-414`（`pageSize` 对 `page.rotation` 为 90/270 时交换宽高）
  - `ios/MilesWrite/Canvas/NotePages.swift:398-425`（屏幕笔迹坐标以旋转后的 `pageSize` 为准）
- 触发条件：导入的 PDF 某页带 `/Rotate` 90/180/270（扫描讲义常见）；在阅读器中批注后，「分享」带批注的 PDF。
- 机制：屏幕上笔迹坐标系是「旋转后的显示空间」（`pageSize` 已交换宽高）。`addAnnotations` 用 `getDrawingTransform(.cropBox, rect: display, rotate: 0)` 建立变换，然后把注释写入 PDF 页的未旋转用户空间。`rotate: 0` 没有考虑 `page.rotation`，所以显示空间与页面空间被混为一谈；`/Rotate 180` 时还会出现镜像。
- 反证检查：
  - 导入时没有把 `/Rotate` 归一化为 0（搜索 `setRotation`、`rotation = 0`、`Rotate` 在 Documents 与 Canvas 中均无归一化逻辑；`FilePanel.swift:334` 的 `item.rotation = 0` 是块的旋转，不是页的旋转）。
  - 测试中的 `rotation` 只针对块旋转（`DocumentInk.swift:54-84`、`ObjectGestures.swift:167`、`WindowAndToolbar.swift:96`），没有 PDF 页 `/Rotate` 的注释导出测试。
  - `DocsRender.swift:505` 在没有笔迹时直接返回原件，因此未旋转页没有问题，只有有笔迹的旋转页会错。
- 根本原因：显示坐标与 PDF 页坐标之间缺少对 `page.rotation` 的逆变换。
- 对学生/开发者的影响：学生把批注 PDF 发给老师，批注可能落在错误的位置或方向，但原件、画布笔迹与原 PDF 都不会被改动（非数据丢失，属于输出错误）。
- 推荐方案：在 `addAnnotations` 中按 `page.rotation` 构造显示空间到页面空间的逆变换，并让 `pageSize` 的语义与变换保持一致；用 0/90/180/270 四个合成旋转 PDF 写固定夹具测试，比较导出 PDF 的注释 bounds 与屏幕笔迹位置。
- 替代方案：若 PDFKit 的 `getDrawingTransform` 参数语义更直接，可用 `rotate: page.rotation`，但必须用夹具证明。
- 预期收益：旋转扫描页的批注导出正确。
- 实施成本：小（局部函数 + 夹具测试）。
- 回归风险：中。影响所有带注释的 PDF 导出；需确认未旋转页的结果不变。
- 验收标准：四种旋转夹具导出后，注释位置与屏幕显示一致（允许像素误差）；未旋转页的已有测试结果不变；原件字节在无笔迹时保持不变。
- 可信度：源码逻辑 高；视觉结果 待验证。

### FLOW-02  P2  整本 PDF 导出的笔迹是位图，单附件按笔迹特征选择注释类型
- 证据状态：【确认】代码路径不同。
- 位置：`Canvas/NotePages.swift:306-345`（`writePDFPages` 用 `raster: 2`）与 `:426-444`（`image(from:scale:)` 光栅化）；单附件走 `DocsRender.swift:514-610`。简单等宽钢笔、单线笔可写入矢量 Ink。遮罩、明显变宽、非均匀或偏低的不透明度和其他笔型通过 Stamp 保留外观。
- 影响：整本导出的笔迹不可选中、不可搜索，放大后可能模糊；两种导出行为不一致，学生无法预期。文件体积未测量。
- 推荐：先在真机上测量整本 PDF 的文件大小与缩放清晰度，再决定是否在整本导出中引入矢量路径（PencilKit 笔迹可以矢量化，但有成本与一致性问题）。在做决定前不要改动。
- 可信度：路径差异 高；产品影响 待测量。

### FLOW-03  P1（产品决策）  录音在锁屏或切换 App 时立即暂停，且没有后台录音模式
- 证据状态：【确认】代码与 Info.plist；【推演】实际行为（需真机验证锁屏和中断）。
- 位置：
  - `ios/MilesWrite/App/WritingDesk.swift:145-150`：`scenePhase != .active` 时执行 `board.voice.interrupt()`，它会在录音中调用 `togglePause()`（`Storage/RecordingSession.swift:638-648`）。
  - `ios/MilesWrite/Info.plist:7`：`UIBackgroundModes` 只有 `processing`，没有 `audio`。
  - `RecordingSession.swift:447-451`：仅监听 `AVAudioSession.interruptionNotification` 的 `.began`，没有 `.ended` 处理。
- 反证检查：
  - 未找到原生侧关于锁屏录音的产品决定。`docs/web.md:7` 写的是「切到后台会暂停」，只针对网页版。
  - `docs/product/UX_AUDIT.md:67` 把「锁屏」列为待验证项，说明这一点尚未定案。
  - `docs/decisions/recording-work-ownership.md` 未涉及锁屏。
- 影响：学生「上课录音、同时用其他 App 查资料或锁屏」时，录音会静默暂停；学生可能误以为仍在录。这与产品目标中「一整节课」直接冲突。
- 推荐（需要产品决定）：
  1. 若要支持锁屏录音：加入 `audio` 后台模式、保留录音指示、在录音开始时说明，并确认 App Review 合规；
  2. 若保持暂停：录音界面和锁屏前应明确显示「已暂停」，切回前台时提示用户继续，并保证中断时的草稿已 checkpoint。
- 替代方案：中断后自动续录（仍需用户确认），风险在于录音被不知情地继续。
- 预期收益：减少「以为录了其实没录」的误解，符合「可靠完成一整节课」。
- 实施成本：中（需要产品与合规决定）。
- 回归风险：中（涉及后台权限与隐私提示）。
- 验收标准：真机上录音 60 秒后锁屏 2 分钟、解锁，检查录音是否继续或是否显示明确的暂停状态；草稿时长与 UI 一致。
- 可信度：代码 高；产品预期 需用户裁决。

### FLOW-04  P2  切换笔记时，上一段录音的写入失败提示会丢失（Issue #359 机制确认）
- 证据状态：【确认】调用链；【推演】实际 UI 结果，未运行。
- 位置：
  - `ios/MilesWrite/App/DeskPresentation.swift:119`：切换或退出时 `board.voice.leave()`。
  - `Storage/RecordingSession.swift:894-896`：`leave()` → `finish()`；`finish()` 中 `commit` 失败会设置 `self.error`（约 `:656-661`），随后 `close()`。
  - `WritingDesk.swift:64,115`：`CanvasController` 是每个 `WritingDesk` 的 `StateObject`，离开后旧 `voice.error` 随实例丢弃。
- 反证检查：草稿并未丢失——`commit` 失败时 `retireDraft` 与 `interruptedFiles` 会把草稿保留在 `*.interrupted-<UUID>`，并在再次打开笔记时通过 `board.voice.recover()` 找回（`DeskCanvas.swift:52`）。因此这是**错误提示丢失**，而不是录音数据丢失。
- 影响：学生以为录音已经写入，实际上草稿仍在原笔记，需要回到原笔记才能找到。
- 推荐：在切换笔记前检查 `voice.error`（或本次 `finish` 的结果），若失败则在原笔记上停留或弹出提示，并说明草稿位置；成功路径不变。
- 替代方案：把错误作为书架级通知保存。
- 验收标准：合成笔记 A 中录段写入失败后切到 B，B 或书架上必须有明确提示，且 A 的草稿可找回。
- 可信度：机制 高；UI 结果 待验证。

### FLOW-05  P2  首次书架的「知道了」同时撤销了使用教程入口（Issue #381 确认）
- 证据状态：【确认】源码；【推演】UI 结果。
- 位置：`ios/MilesWrite/Settings/SettingsTutorial.swift:118-145`。`didShow` 之后 `offer` 不再是 pending，`firstVisit` 变为 false，整张卡（含「使用教程」按钮）一起消失；点击确认时 `keepOfferVisible = false` 也会促成这一结果。
- 影响：首次用户想先读隐私说明、再看教程时，书架上的教程入口消失，只能到「设置 → 关于」找回。
- 推荐：确认隐私说明时只关闭说明，不清除本次教程入口；教程入口的显示只依赖 `keepOfferVisible` 与是否已看过。
- 验收标准：首次书架点「知道了」后，「使用教程」仍可点；冷启动不会重复自动弹出。
- 可信度：源码 高。

### FLOW-06  P2（部分修复，残留）  PDF 讲义插页在无 picker 分支仍使用「当前页」（Issue #378 的残留）
- 证据状态：【确认】工具栏路径已修复；【推演】残留路径是否可由用户触发，需核对入口。
- 位置：
  - 已修复：`Documents/DeskImport.swift:59-71`，工具栏路径使用 `capturedPage` 调用 `insertPages(..., after: capturedPage)`。
  - 残留：`Documents/DeskImport.swift:249-252`，当 `picker == nil` 且单页时调用 `board.insertPages([...])` 没有 `after:`，使用插入时的当前页；`Canvas/DeskActions.swift:233` 的文件导入路径调用 `stageDocument(candidate)` 时没有 picker。
- 反证：Issue #378 引用的旧提交 `37f2540` 与主线已不同；主线的工具栏路径已有 `DeskPDFPageInsertion` 与 `destinationPage` 的保护。
- 影响：若用户通过无 picker 的文件导入路径插入单页 PDF，插页位置可能跟随已翻到的页。
- 推荐：让所有单页插入都携带捕获页；无法确认捕获页时要求重选，不使用当前页。
- 验收标准：在导入处理期间翻到另一页，插入仍在原页之后，或明确提示重选。
- 可信度：残留路径 中（需确认入口）。

### FLOW-07  P2  录音与保存失败的错误文案未按类型区分（磁盘满）
- 证据状态：【推演】。
- 位置：`Storage/Recording.swift:266-270`（`fail(error.localizedDescription)`）；`Storage/RecordingSession.swift:587`（`self.error = message`）。对比 `Canvas/CanvasSaving.swift:81` 把 `ENOSPC` 映射为 `.space` 并给出指引。
- 影响：录音写盘失败（如磁盘满）时，学生看到的是系统原始描述，而不是「存储空间不足，请清理后继续」之类的指引。
- 推荐：录音失败也按 `ENOSPC` 等类型映射为统一的 `SaveFailure`/指引文案。
- 验收标准：合成小卷或受限磁盘下录音写满，弹出的文案与保存失败的指引一致。
- 可信度：推演。

### FLOW-08  P3  录音写入跟不上时会直接结束录音（已有保护，记录为风险）
- 证据状态：【确认】。
- 位置：`Storage/Recording.swift:245-262`。写入队列满时调用 `fail("录音写入跟不上，已保留已录部分。")`，随即停止录音。
- 评价：有保护（保留已录部分），但没有对学生说明可以继续录音；长时间高负载（如同时 OCR）时可能触发。
- 推荐：写入压力下先降级（如暂停非关键任务）而不是直接结束；无法降级时才结束。需要真机压力测试。

## 三、值得保留的设计

1. **原子发布与双代恢复**：`Storage/BoardStore.swift` 与 `BoardArchive.swift` 用 `rename`、硬链接和一字节 slot 发布上一代，并用 UUID 绑定日志后缀，崩溃在两次 rename 之间时两代都可读。这是本项目最可靠的部分。
2. **不覆盖写入**：`BoardRecovery.swift` 的 `publishFreshRecovery` 使用 `RENAME_EXCL` 与 `O_NOFOLLOW`，失败时只删除自己拥有的项目。`NotebookBackup.swift` 使用 `withoutOverwriting` 与 staging 目录。
3. **草稿与原件分离**：`Documents/ReaderMarkupSave.swift` 先写草稿（带 `commitID`），提交成功后只删除匹配的草稿，不会误删其他草稿。
4. **录音草稿不丢**：`RecordingSession.retireDraft` 把未封装的草稿隔离到 `interrupted-<UUID>`，不直接删除。
5. **导出的所有权守卫**：`Documents/DeskSharing.swift`（`ownsDeskWork`）与 `Documents/DeskPDFExport.swift`（`NotebookPDFExportTicket`）在异步完成后检查工作区、代际与笔记身份，避免过期结果被展示。
6. **课堂 HTML 的音频分块**：`Storage/ClassroomExport.swift` 用 192KB 对齐分块写入 base64，避免一次性占用内存，并在每块前检查取消。
7. **ENOSPC 分类**：`Canvas/CanvasSaving.swift:81` 把磁盘满映射为专门状态（录音路径需要同样处理，见 FLOW-07）。

## 四、未覆盖范围

- 书写、擦除、缩放、套索等画布交互（场景 5）。
- 阅读器翻页与连续 PDF 的真机表现（场景 4）。
- 搜索与题卡的定位（场景 9、10），Issue #355、#357、#397、#399 未逐条复核源码。
- Issue #380（纹理重选在备用页产生空白页）未核对。
- Issue #379（返回书架后的迟到分享）：主线 `DeskSharing.swift:102` 的 `ownsDeskWork` 和 `panel == nil` 守卫看起来已覆盖，但未实测，判断为「大概率已修复，待验证」。
- 云同步与冲突解决（场景 15 的云部分），属于 Sync 线。
- 录音的真机行为：中断、路由切换、锁屏、磁盘满、长时间（90 分钟以上）录音均未验证。
- 导出 PDF 与 HTML 的内容正确性仅通过源码推演，未在设备上打开检查。
- 无网络、误删恢复（回收站）、从备份恢复为新副本的 UI 路径未完整追踪。

## 五、复核历史 Issue 结论

| Issue | 本轮结论 |
|---|---|
| #355 AI 首问失败后重试 | 未复核源码 |
| #357 题卡回到原题（分页页序） | 未复核源码 |
| #359 切本时录音错误丢失 | 机制确认（FLOW-04）；草稿未丢失 |
| #378 插页位置跟随当前页 | 工具栏路径已修复；无 picker 残留（FLOW-06） |
| #379 返回书架后迟到的分享面板 | 主线已有守卫，大概率已修复，待验证 |
| #380 纹理重选在备用页产生空白页 | 未核对 |
| #381 「知道了」撤销教程入口 | 确认（FLOW-05） |
| #397 文字框编辑后返回搜索结果 | 未复核源码 |
| #399 返回书架后朗读未结束 | 未复核源码 |

## 六、给后续步骤的建议

1. 旋转 PDF 批注导出（FLOW-01）应优先实施，并用四种旋转夹具证明。
2. 锁屏录音（FLOW-03）需要产品决策，建议先由所有者裁定，再开实现任务。
3. FLOW-04、FLOW-05、FLOW-07 都是局部修复，适合作为独立的小任务。
4. 所有 P0/P1 的「推演」部分需要真机或模拟器验证，本轮未做。
