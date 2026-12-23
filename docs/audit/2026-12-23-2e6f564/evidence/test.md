# 测试体系审计（TEST）
基线: main@2e6f564fce4ed88f3f224c7fcbb8cf37a3b333b2 · 只读静态分析 + gh 只读查询；未安装、未编译、未运行任何测试。
统计脚本: /root/gn-audit/notes/scripts/test_stats.py（python3 -I，只读解析）

## 0. 关键数字（已测量，静态）
| 项 | 数值 | 证据 |
|---|---|---|
| XCTest 方法 | 625（Tests 与 UITests 合计，无重名） | test_stats.py |
| XCTest 断言调用 | 5605 | grep 计数 |
| XCTest 无断言用例 | 1 | test_stats.py |
| XCTest 内固定/轮询休眠 | 18 个用例含 sleep/asyncAfter | test_stats.py |
| XCTSkip | 3（均为环境门禁，非失败掩盖） | grep |
| UI 测试方法 | 30 | test_stats.py |
| Python 测试 | 42 文件 / 331 方法 / 1344 断言 | test_stats.py |
| 网页 tests/ | 64 个可执行脚本 / 约 7000 行 / 仅 3 个断言数 <3 | test_stats.py |
| 网页 tests/ 常规 PR 路径可达 | 16 / 64（含 `test:server` 目录调用的 9 个服务端脚本）；其余 48 个仅手动 `extra_suite` 或本地 | `checks.yml` 显式引用 + `test:server`/`test:smoke` 目录 |
| 测试计划 | 6 个；IntegrationTests 跳过 24 个顶层类，UITests 计划 selectedTests=0 | xctestplan JSON |
| 近 100 次 Actions（main+PR） | success 91 / failure 4 / skipped 5 | gh run list |
| iOS 运行（最近 33 次成功） | 中位 29.2 分钟，P95 约 135 分钟 | gh run view 时间戳 |

## 1. 发现（编号 TEST-xx）

### TEST-01 · P1 · 已源码确认 · 网页测试大部分不在常规 PR 中执行
- 证据: `.github/workflows/checks.yml:148-156` 仅常规执行 `test:server`、`test:smoke`、`tests/ui/board-home.mjs` 和少数 `tests/assistant|documents|canvas|ink` 单文件；其余分组只在 `workflow_dispatch` 的 `extra_suite` 中手动选择（`checks.yml:152-157`）。`tools/ci/pr_scope.py:156-160` 对 web 只分 `server` / `BROWSER` / `WEB_CHECKS` 三档，不按改动选 `tests/<组>`。
- 影响: `tests/` 共 64 个脚本，常规 PR 路径仅执行 16 个（含 `test:server` 的 9 个服务端脚本、smoke 与 board-home、以及 5 个显式文件）；其余 48 个只在手动 `extra_suite` 或本地运行。改动 `src/canvas`、`src/render`、`src/sync` 的 PR 只跑 smoke 与 board-home，很可能漏掉对应的已有测试。
- 反证检查: 我检查了 `scripts/test.mjs` 的目录调用，`test:<组>` 只在手动或本地使用；未发现 `pr_scope.py` 把 `tests/<组>` 映射到改动。若另有未纳入仓库的调度，需在专用 Mac 上核对（未验证）。
- 建议: 在 `pr_scope.py` 增加「改动路径 → 测试组」映射（与 iOS `pr_tests.py` 对齐），并给出每组的 CI 时长预算。
- 验收: 对样例 PR（仅改 `src/render/`）的 `pr_scope` 输出必须包含 `render` 组；并有单测覆盖。
- 成本: 中（约 1-2 天）；风险低（只增加执行，不删除）。

### TEST-02 · P1 · 已源码确认 · iOS 测试计划存在大面积"隐形"排除，需要审计 IntegrationTests 的 24 个跳过项
- 证据: `ios/TestPlans/IntegrationTests.xctestplan` 的 `skippedTests` 包含 `AssistantTests, BoardTests, CloudTests, DriveV2ReplayTests` 等 24 个顶层类（用于避免与其他计划重复）。`UITests.xctestplan` 的 selectedTests 为 0（靠整个 target 收录）。
- 影响: 重复收录与遗漏依赖 `ios/ci/check-test-plans.py` 的脚本检查，而不是 Xcode 原生校验；该脚本只在静态层面对分区做"不漏不重"检查，未在本审计中执行。
- 反证: `ios/ci/test_shards.py`、`test_lanes.py` 等 Python 测试覆盖了该脚本的部分分支（脚本统计其断言数分别为 83、87，仅作规模参考），因此不是完全无人检查。
- 建议: 让 `check-test-plans.py` 的分区结果也作为 Xcode 计划的生成产物（或 CI 硬门禁）；每次改名后必须运行。
- 验收: 人为新增一个未归类的测试类，CI 必须失败。
- 成本: 低-中。风险: 低。

### TEST-03 · P2 · 已源码确认 · 大量 XCTest 使用固定预算的轮询循环，失败时诊断信息弱
- 证据: `ios/MilesWriteTests/BoardTests/PagedOpening.swift:141,148`：`for _ in 0..<200 where editor.openingReadOnly { try await Task.sleep(10ms) }` 之后直接断言，超时只表现为"仍为 true"，无超时文案。同类模式见 `InteropTests/NotebookOpening.swift:100`、`InteropTests/RecordingOpening.swift:56,204,273`（用 deadline，相对更好）、`BoardTests/BoardAutosave.swift:17`（`15 秒` deadline）。
- 影响: 在慢机器或模拟器负载时，表现为偶发断言失败而非"等待超时"，增加误判与重跑成本（仓库规则要求"不盲目重跑"，但失败信息不足会迫使重跑）。
- 反证: 这些循环并非在吞掉失败（断言仍在），所以不是"掩盖失败"，只是诊断性差。
- 建议: 统一为公共 `awaitCondition(timeout:, message:)` 辅助函数，失败时打印超时与最后状态；与 UI 的 `becomesHittable(within:)` 风格对齐。
- 验收: 人为令条件永不成立时，失败信息包含"等待超时 + 最后状态"。
- 成本: 低（约 0.5 天）；风险: 低。
- 证据可信度: 源码确认；未复现慢机器失败。

### TEST-04 · P2 · 已源码确认 · 一个历史大提交删除 53 行 Python 源码守卫断言，属于随功能删除而非削弱
- 证据: 提交 `4353f597`（"后台打开大型笔记，按完整版本重试并隔离只读分页预览"）删除了 `ios/ci/test_paged_canvas_handoff.py`、`test_paged_stage_recovery.py`、`test_paged_stage_sql.py`，共 341 行，并同时删除了被守卫的 `PagedCanvasGestureGate.swift`、`PagedUndoCoordinator.swift`、`NotebookChunkLab.swift` 中的对应代码（`git show --stat 4353f597`）。`BoardTests.swift` 同一提交对 `BoardTests.swift` 的改动为 666 行（`git show --stat` 的增删合计，不是净删行数），其中相当部分迁移到了拆分文件（如 `BoardTests/PagedOpening.swift`），具体比例未逐行核对。
- 验证方法: 我抽查了 `PagedOwnership` 相关 19 行断言，当前仓库已无该符号（`grep` 无结果），说明被测对象随之删除。
- 结论: 不构成"削弱断言"。但说明一个问题：**大型拆分提交的断言总数无法直接用 diff 行数判断**，需要用"原用例标识 → 新标识 + 断言行"对照（仓库已有此规则，见 `ios/MilesWriteTests/AGENTS.md`）。
- 反证: 我未逐行核对迁移后的每一条断言是否都保留；这是未验证的部分。
- 建议: 把"标识 + 断言数"差异纳入 `check-test-plans.py` 的输出，作为 PR 审阅强制项。
- 验收: 对 `4353f597` 重放该检查，输出的断言总数差应可解释为被删生产代码。
- 成本: 中。风险: 低。证据可信度: 源码与 git 确认；逐断言迁移未复核。

### TEST-05 · P2 · 已源码确认 · 测试与生产代码中存在"只为测试存在"的钩子（轻度）
- 证据: `ios/MilesWrite/Storage/BoardStore.swift:16` `var beforeWrite: (@Sendable (WritePoint) throws -> Void)?` 为测试注入点，被 `BoardTests/BoardAutosave.swift` 中的 `testSaveBeforeSwitchWinsAgainstQueuedSnapshot` 使用（未核对具体行号）。全仓 `#if DEBUG` 出现 30 次（19 个文件）。
- 影响: 钩子本身是合理的故障注入（这是可取的），但需要检查 Release 构建中是否被剥离；未在本审计中核对编译输出。
- 反证: 故障注入点是测试"真实生产路径"的必要方式，这一条属于值得保留的做法。
- 建议: 列出所有 `#if DEBUG` 钩子清单并标注"Release 不可达"，纳入审计报告 06。
- 证据可信度: 源码确认计数；Release 剥离未验证。

### TEST-06 · P2 · 已源码确认 · 源码/文档字符串匹配测试占比不小，且与行为测试混合在一起
- 证据:
  - Python：`ios/ci/test_paged_opening_retry.py` 用手写的 `open_trace` 参考模型，再对 `PagedOpening.swift` 等源码做 `assertIn` 子串匹配（文件头注释明确写"Noncompiling model/source contracts"）。`tools/ci/test_light_routes.py` 共 64 个 `assertIn`，主要检查工作流 YAML 中的字符串是否存在。`tools/ci/test_module_docs.py` 检查文档链接。
  - Swift：`ios/MilesWriteTests/*`、`ios/MilesWriteUITests/*` 中多个用例以 `#filePath` 作为断言的诊断位置（这是正常用法，我判定**不计入**源码匹配）。
- 影响: 这类测试能保证"配置/文档中有某字符串"，但不能保证产品行为。`test_paged_opening_retry.py` 的参考模型可能与真实 Swift 代码逐渐分叉，形成"绿色但无保护"的测试。
- 反证: 对 CI 策略与工作流安全（`test_light_routes.py` 检查 fork 审批门禁字符串）而言，字符串检查是合适的，因为其威胁模型就是配置漂移。
- 建议: 对"参考模型"类测试（`test_paged_opening_retry.py` 一类）增加一条：模型中的每个分支必须有对应的 Swift 端 XCTest 证明（或在 Swift 端同名用例中引用）；否则标注为"契约而非行为"。
- 验收: 参考模型的分支数与 Swift 端的可驱动用例数列在同一表里。
- 成本: 中。风险: 低。

### TEST-07 · P2 · 已源码确认 · 网页 tests/ 中 3 个脚本断言极少（或为无断言夹具）
- 证据: `tests/canvas/board-review.mjs`（2 条断言 / 45 行）、`tests/ink/lasso-erasure.mjs`（2 条断言 / 53 行）；`tests/fixtures/chatkit-events.mjs` 为纯数据夹具（0 断言，合理）。
- 影响: `lasso-erasure.mjs` 出现在 `docs/testing.md` 的"笔迹与套索"必跑入口中，断言稀薄可能让该入口形式大于实质。
- 反证: 我未逐行阅读这两个文件，只看到了断言数。它们可能依赖 `assertPixel` 类的辅助函数（这种辅助函数不计入 `assert` 关键词）。
- 建议: 人工精读这两个文件，确认是否通过辅助函数断言；若否，补断言。
- 证据可信度: 启发式计数，未精读。**需要复核**。

### TEST-08 · P2 · 已源码确认 · 网页性能/帧率测试使用硬编码阈值与固定等待，存在不稳定风险
- 证据: `tests/render/render-performance.mjs` 中 4 处固定等待，并用 `fps[111]=3` 等构造合成帧数据；`tests/render/*.mjs` 合计 5+4+4+2+1 处 `setTimeout/waitForTimeout`。`tests/ui/power-saving.mjs` 3 处。网页测试中约 16 个文件含 `setTimeout`/`waitForTimeout`/`sleep`，另有 24 处 `Date.now`/`performance.now` 计时调用（`grep` 行数）。
- 影响: 这些测试对 CI 机器负载敏感；若 CI 在 `miles-web` 上与其他任务共享资源，出现不稳定的可能性高。
- 反证: 部分帧率测试明确依赖 Vulkan/SwiftShader（`docs/testing.md` 已注明），不是随机失败；我未运行它们，无法判断实际不稳定率。
- 建议: 对性能阈值改为"同机相对基线 + 多次取中位数"，与 `docs/testing.md` 中的"同机同提交多次运行"规则对齐。
- 证据可信度: 源码确认模式；不稳定率未测量。

### TEST-09 · P3 · 已源码确认 · XCTSkip 与 UI 测试对环境变量的依赖
- 证据: `ios/MilesWriteUITests/SettingsNavigationTests.swift:79`、`SettingsNavigationTests/HistoryAndShelf.swift:6` 在缺少 `SIMULATOR_UDID` 时跳过。`ios/MilesWriteTests/SettingsTests/StudyShortcuts.swift:25` 在无完整文件保护的探测卷时跳过。
- 影响: 在 CI 中若环境变量丢失，测试会被"跳过"而显示为通过（XCTSkip 在部分报告中不显眼）。需确认 CI 解析结果时把 skipped 计为需要解释的状态。
- 建议: 在 CI 结果汇总中单独列出 skipped 数，并要求 `SIMULATOR_UDID` 缺失时直接失败（在 CI 环境）。
- 证据可信度: 源码确认；CI 汇总是否已显示 skipped 未验证。

### TEST-10 · P1 · 已 gh 确认 · 近期 iOS PR 失败与界面准备相关，需要区分
- 证据: 近期失败运行 `51133000553`（设置界面分片）、`51129553474`、`50991355234`（`verify-device` 与 `simulator` 同时失败）。`gh run view --log-failed` 对 `51133000553` 返回为空（日志可能已过期或需要专用权限，未能取到失败断言）。
- 影响: 无法从公开数据判断失败是产品断言失败还是界面准备失败（仓库规则要求区分二者）。这是**证据缺口**而非已确认缺陷。
- 建议: 由专用 Mac 持有者提供失败首个步骤与 `.xcresult` 摘要，才能判断。
- 证据可信度: 失败事实已确认；失败原因未确认。

### TEST-11 · P2 · 已源码确认 · 同名测试未重复，但 `pr_tests.py` 映射的正确性依赖于人工登记
- 证据: 625 个方法名在 Tests/UITests 中无重名（脚本核对）。`docs/testing.md` 明确说明选测依赖 `ios/ci/pr_impact.py` 对"直接使用的类型"登记，而"静态类型引用不是完整调用图"（原文）。
- 影响: 选测可能漏掉通过协议、通知或 `Environment` 间接依赖的测试。这一点仓库已自我声明；本审计认为风险需要被量化。
- 建议: 用 `pr_impact.py` 对历史 20 个真实修复提交做回放，测量"应选而未选"的比率。
- 证据可信度: 文档自述已确认；漏测率未测量。

## 2. 覆盖矩阵（功能 × 风险 × 生产代码 × 测试）
说明：以下为基于文件名与测试类的映射，未运行覆盖率工具。"已有"指存在对应测试入口；"CI 常规"指在普通 PR 中自动执行。

| 功能 | 风险 | 生产代码 | 测试入口 | CI 常规 | 备注 |
|---|---|---|---|---|---|
| 笔迹输入/预测/擦除 | 高 | `ios/MilesWrite/Ink/*`, `Canvas/CanvasInkInput.swift` | `PencilTests`, `InkModelTests`, `tests/ink/*`（9） | 原生按改动选测；网页仅 `ink-stability`、`lasso-erasure` | 真机延迟不可测；`tests/ink` 9 个中仅 `ink-stability` 被常规执行，8 个不执行 |
| 保存/撤销/恢复 | 极高 | `Storage/BoardStore.swift`, `Canvas/CanvasSaving.swift`, `CanvasHistory.swift` | `BoardTests/*`, `StorageTransactionTests`, `CheckpointRecovery` | 原生 `StorageTests` 计划 | 最强的一块：故障注入+字节比对（`BoardAutosave`、`StorageTransactionTests`） |
| 分页打开/只读对照 | 高 | `Storage/PagedOpening.swift`, `Canvas/NotePages.swift` | `BoardTests/PagedOpening.swift`，`test_paged_opening_retry.py` | 是 | 固定预算轮询（TEST-03）；Python 为参考模型（TEST-06） |
| PDF 导入/批注/导出 | 高 | `Documents/Docs*.swift` | `DocsTests/*`、`WritingTests/DocumentExport` | 是（UI） | 导出 PDF 正确性仅靠 `DocumentSharing`/`PDFPermissions`，未见内容像素比对 |
| Drive/iCloud 同步与冲突 | 极高 | `Sync/CloudDrive.swift`, `CloudMerge.swift` | `CloudTests/*`, `DriveV2ReplayTests`, `tests/sync/*`（3，常规 PR 路径 0 个） | 原生 `StorageTests`；网页 sync 组手动 | 网页同步组几乎不在常规 CI |
| 账户隔离/授权 | 极高 | `Sync/CloudAccount.swift`, `NativeServices/WebConsent` | `CloudSessionTests`, `NativeServicesTests/WebConsent`, `tests/server/*`（9，常规仅 `test:server`） | `test:server` 常规 | 服务端组是常规的，较好 |
| 本机搜索/OCR | 高 | `Search/*` | `SearchTests/*`, `tests/search/*`（2）| 原生 `SearchTests` 常规；OCR 真模型单独 `ios/ci/test.sh ocr` | 真 OCR 模型 CDN 不在常规；`tests/search` 不在常规 |
| AI 助教 | 高 | `Assistant/*` | `AssistantTests/*`, `TutorPracticeTests`, `tests/assistant/*`（10） | 原生 `AssistantTests` 计划；网页仅 `ipad-tutor`、`assistant-objects` | 授权范围与截图绑定有 `TutorContextTests`；网页 8 个不常规 |
| 录音 | 中 | `Storage/RecordingSession.swift` | `BoardTests/RecordingCapture`, `RecordingNavigation`, `InteropTests/RecordingOpening` | 原生 | 真实麦克风未测 |
| 渲染/省电/帧率 | 中 | `src/render/*`、`Ink/InkTiles.swift` | `tests/render/*`（7）、`tests/ui/power-saving.mjs` | 手动（`extra_suite=render`） | 性能数据不可由 CI 复现（TEST-08） |
| 首页/书架 | 中 | `App/HomeView.swift`, `PersonalShelf.swift` | `HomeTests.swift`（UI）、`BoardTests/ShelfArchive`, `LibraryRecovery` | 原生 `home` 专项 | |
| 设置/教程/导航 | 低-中 | `Settings/*`, `App/*` | `SettingsTests`, `SettingsNavigationTests` | 原生 `settings` 专项 | `SIMULATOR_UDID` 缺失会跳过（TEST-09） |
| 本地化 | 中 | `ios/MilesWrite/*.xcstrings`, `src/locales` | `LocalizationTests`, `tests/ui/browser-language.mjs` | 部分 | 2 个语言的字符串完整性靠测试而非工具 |
| 真机压感/手掌/高刷 | 高 | PencilKit | 无 | 无 | 仓库自述需真机，合理 |
| 日志/隐私/数据外发 | 高 | `NativeServices/*`, `tests/server/ios-diagnostics.mjs` | `NativeServicesTests`, `tests/server/ios-diagnostics.mjs` | 服务端常规 | 外发内容的"实际字节"是否符合授权，未见专门断言（需报告 05 复核） |

## 3. 当前测试体系真正能保证什么 / 不能保证什么

**能保证（有较强证据）**
- 原生存储与保存事务：故障注入后原件不被覆盖、检查点可恢复、字节级比对（`BoardTests/BoardAutosave`、`BoardTests/CheckpointRecovery`、`StorageTransactionTests`）。这是体系最扎实的部分。
- CI 配置的关键安全门禁（fork 审批、repository_id 守卫等）有字符串级检查（`tools/ci/test_light_routes.py`）；能防配置漂移，但不证明 GitHub 实际行为。
- 测试计划的分区不漏不重（由 `check-test-plans.py` 静态检查；本审计未执行，仅读取其逻辑）。

**不能保证**
- 真机 Apple Pencil 延迟、压感、手掌误触、120Hz 帧稳定（仓库已承认，合理）。
- 网页渲染性能阈值（TEST-08）。
- 常规 PR 中 `tests/` 的大部分组会被执行（TEST-01）。
- 选测不漏（TEST-11）：静态类型引用不是调用图。
- 导出 PDF 的视觉正确性（未见像素级比对）。
- 参考模型测试（Python `open_trace`）与 Swift 实现保持一致（TEST-06）。
- 界面用例的失败原因（产品断言 vs 准备失败）：无法从公开日志判断（TEST-10）。

## 4. 不降低覆盖的提速方案
1. **按改动选网页测试组**（TEST-01）：收益最大，把常规 PR 的网页时长从"固定 smoke"变成"按改动"。覆盖不降，反而提高。
2. **统一等待辅助函数**（TEST-03）：减少偶发失败与重跑，间接节省 iOS 模拟器时间（中位 29 分钟、P95 135 分钟）。
3. **用 Xcode test plan 的 `parallelizable` 与已审查的 Core 组**：仓库已在 `CoreTests` 使用并行，并已有规则要求逐方法审查；可逐步把纯逻辑方法迁入（已有机制，不新增风险）。
4. **把 `check-test-plans.py` 作为 Xcode 计划的硬门禁**（TEST-02），避免漏收造成的"假性覆盖"。
5. **不建议**：删除 `tests/` 中低断言脚本（TEST-07）或减少 IntegrationTests 的排除项来"提速"——这会降低覆盖。

## 5. 值得保留的设计
- **故障注入 + 字节比对**（`BoardStore.beforeWrite`、`BoardTests/*`）：直接测试崩溃与并发，比 mock 更接近真实。
- **`scripts/test.mjs` 分组运行**：每个测试独立进程、失败后继续收集、最后统一返回非零，结构清楚，且拒绝线上 URL（防误用生产数据）。
- **`tests/smoke/browser.mjs` 的离线模拟**：通过断开本地 origin 验证会话 API 真正不可用，而不是只 mock 掉。
- **XCTest 测试标识稳定性**：625 个方法名无重名，拆分时要求对照基线标识（`ios/MilesWriteTests/AGENTS.md`），这是防止静默丢测的好规则。
- **`#filePath` 诊断位置**：正确使用，不是源码匹配。

## 6. 未覆盖 / 未验证
- 未安装依赖、未编译、未运行任何 XCTest 或 node 测试；所有"通过/失败"结论未经实测。
- 未获取 `.xcresult` 或完整失败日志（TEST-10）。`gh run view --log-failed` 对所选运行返回为空。
- 未运行 `check-test-plans.py`，只读取了计划 JSON。
- 未对 `tests/` 每个文件逐行精读；TEST-07 的两个脚本仅按计数判断。
- 未测量任何覆盖率百分比（无覆盖率工具产物）。
- 未核对 Release 构建是否剥离 `#if DEBUG` 钩子（TEST-05）。
- 未核对 CI 汇总是否突出显示 skipped（TEST-09）。
- 未进行历史选测回放，因此 TEST-11 的漏测率未知。

## 7. 数据局限
- "无断言"启发式只识别 `XCT*`/`#expect`，漏掉自定义断言辅助函数，所以 "1 个无断言用例" 可能低估。
- 网页断言计数用关键词（assert/expect/ok/equal/throw），同样可能低估辅助函数断言。
- gh 查询仅覆盖最近 100 次运行，不足以得出长期失败率。
