# 07 · 测试体系与覆盖（iOS）

基线：`main@2e6f564`。范围：iOS 的单元测试、UI 测试、测试计划、iOS 相关的 CI 脚本测试。网页测试（`tests/`）不在本轮范围。

**本轮没有运行任何测试**，所有“通过”“失败”的结论只指向源码与历史记录，不代表当前是否真的通过。

## 一、测试资产（实测，静态统计）

| 项 | 数值 | 来源 |
|---|---|---|
| XCTest 方法（单元 + UI 合计，无重名） | 625 | `func test` 计数 |
| XCTest 中 `XCTAssert` 类调用 | 5,605 | grep 计数 |
| 无断言的用例 | 1 | 脚本统计 |
| 含固定休眠或异步等待的用例 | 18 | 脚本统计 |
| `XCTSkip` | 3 | 均为环境门禁 |
| UI 测试方法 | 30 | 脚本统计 |
| 测试计划（`.xctestplan`） | 6 | `ios/TestPlans/` |
| iOS 相关的 Python 测试（`ios/ci`、`tools/ci`） | 42 个文件、331 个方法、1,344 个断言 | 脚本统计 |

## 二、测试计划的真实结构

| 计划 | 覆盖的测试类（选择） | 说明 |
|---|---|---|
| `CoreTests` | 选中 5 个条目 | 核心 |
| `InkTests` | 选中 4 个条目 | 笔迹 |
| `AssistantTests` | 选中 8 个条目 | 助教 |
| `StorageTests` | 选中 6 个条目 | 存储与事务 |
| `IntegrationTests` | 其余类，但排除了 15 个顶层类 | 见下文 |
| `UITests` | 全部 UI 测试（`selectedTests` 为空，即不限定） | |

### 2.1 IntegrationTests 的排除（修正）

- 初步结论认为 IntegrationTests 排除了 24 个顶层类，形成“大面积隐形排除”（TEST-02，原 P1）。
- **经主审核对**：脚本计数的 24 是条目数，包含方法级排除。顶层类排除为 15 个，**每一个都在其他计划中被选中**。唯一的方法级有意排除是 `SearchTests.testLivePaddleModelsAndVerifiedCacheReuse`（依赖在线模型）。
- 另一个误读也需要纠正：`UITests.xctestplan` 的 `selectedTests` 为空，**表示不限定、全部运行**，不是排除。
- 结论：计划结构复杂，但**没有发现覆盖缺口**。TEST-02 降为 P3。

## 三、覆盖矩阵（功能 × 风险 × 生产代码 × 测试入口）

| 功能 | 风险 | 生产代码 | 测试入口 | CI 常规路径 | 备注 |
|---|---|---|---|---|---|
| 笔迹输入、预测、擦除 | 高 | `Ink/*`，`Canvas/CanvasInkInput.swift` | `PencilTests`，`InkModelTests` | 原生按改动选测 | **真机压感、手掌、延迟未覆盖** |
| 保存、撤销、恢复 | 极高 | `Storage/BoardStore.swift`，`Canvas/CanvasSaving.swift`，`CanvasHistory.swift` | `BoardTests/*`，`StorageTransactionTests`，`CheckpointRecovery` | `StorageTests` 计划 | **本项目最强的测试面**（见第四节） |
| 分页打开、只读对照 | 高 | `Storage/PagedOpening.swift`，`Canvas/NotePages.swift` | `BoardTests/PagedOpening*` | 是 | 固定预算轮询（TEST-03） |
| PDF 导入、批注、导出 | 高 | `Documents/Docs*.swift` | `DocsTests/*`，`WritingTests/DocumentExport` | 是（UI） | **导出 PDF 的内容正确性未见像素比对**；旋转页未覆盖（FLOW-01） |
| Drive 与 iCloud 同步、冲突 | 极高 | `Sync/CloudDrive.swift`，`CloudMerge.swift` | `CloudTests/*`，`DriveV2ReplayTests` | `StorageTests` | 账户与网络路径依赖模拟 |
| 账户隔离与授权 | 极高 | `Sync/CloudAccount.swift`，`WebConsent` | `CloudSessionTests`，`NativeServicesTests/WebConsent` | 原生 | 服务端 Google 删除撤销缺失（SRV-01）未被测试捕获 |
| 本机搜索与 OCR | 高 | `Search/*` | `SearchTests/*` | 原生 `SearchTests` | 真实 OCR 模型不在常规路径，需单独运行 |
| AI 助教 | 高 | `Assistant/*` | `AssistantTests/*`，`TutorPracticeTests` | 原生 `AssistantTests` 计划 | 授权范围与截图绑定有专门测试 |
| 录音 | 中 | `Storage/RecordingSession.swift` | `BoardTests/RecordingCapture`，`RecordingNavigation` | 原生 | **真实麦克风未测**；后台暂停无测试 |
| 首页、书架 | 中 | `App/HomeView.swift`，`PersonalShelf.swift` | `HomeTests`（UI），`BoardTests/ShelfArchive` | 原生 `home` 专项 | |
| 设置、教程、导航 | 低-中 | `Settings/*`，`App/*` | `SettingsTests`，`SettingsNavigationTests` | 原生 `settings` 专项 | `SIMULATOR_UDID` 缺失时跳过（TEST-09） |
| 本地化 | 中 | `ios/MilesWrite/*.xcstrings` | `LocalizationTests` | 部分 | 两种语言完整性靠测试而非工具；**教程按钮名与界面一致性无测试**（UX-07） |
| 真机压感、手掌、高刷 | 高 | PencilKit | 无 | 无 | 仓库自述需真机，合理 |
| 性能与能耗 | 高 | 画布、保存、PDF | 无 | 无 | **没有任何原生性能用例或门禁**（PERF-16） |

## 四、测试真正能保证什么

### 4.1 有较强保证的部分

1. **存储层的故障注入与字节级比对**（`BoardAutosave`、`CheckpointRecovery`、`StorageTransactionTests`）。这是体系中最扎实的部分。它检查的是磁盘上的最终字节，而不只是内存状态。
2. **助教的外发授权与截图绑定**（`AssistantTests`、`NativeServicesTests/WebConsent`）：拒绝、撤权、切换身份时不得发送。
3. **同步的代数守卫**（`CloudTests`）：异步结果不回写到错误的笔记或账户。
4. **分页打开的重试与索引防误重建**：有专门用例覆盖（`BoardTests/PagedOpening`，`LibraryRecovery`）。
5. **测试名的唯一性**：625 个方法名没有重名，拆分测试时要求对照基线标识（仓库规则）。

### 4.2 不能保证的部分

1. **真实 Apple Pencil 的延迟、压感、手掌拒绝、120 Hz 帧稳定性**：只能在真机上验证，模拟器不可替代。
2. **导出 PDF 的视觉正确性**：测试检查了权限与文件结构，但没有像素比对。旋转页、批注位置、整本与单附件的一致性都未被覆盖（FLOW-01、FLOW-02）。
3. **性能与能耗**：没有任何原生性能用例，也没有性能门禁。任何“更快”或“更省电”的说法在当前测试体系下都无法被证明或证伪（PERF-16）。
4. **真实麦克风、录音中断、后台暂停**：未覆盖（FLOW-03）。
5. **真实网络与真实模型**：在线模型测试被有意排除（`testLivePaddleModelsAndVerifiedCacheReuse`）。
6. **界面文案与真实按钮的一致性**：教程指令找不到按钮（UX-07）未被测试捕获。
7. **多窗口并发、断网重试**：未专门覆盖。

## 五、测试本身的质量问题

### TEST-03 · 固定预算轮询，失败诊断弱（P2）

- 大量 XCTest 使用固定次数的循环等待条件，例如 `Storage/PagedOpening.swift:141,148` 一类写法。
- 超时后，测试只表现为“条件仍为假”，没有给出条件的当前值。
- 风险：增加误判，导致重跑。这与 CI 的失败分类直接相关（CI-04）。
- 建议：统一等待辅助函数，超时时输出条件的当前状态与最后观察到的值。

### TEST-04 · 大型拆分提交中的测试删除（P3）

- 提交 `4353f597` 整体删除了 `ios/ci/test_paged_canvas_handoff.py`、`test_paged_stage_recovery.py`、`test_paged_stage_sql.py` 三个 Python 守卫测试（合计约 340 行），同时删除了被守卫的生产代码（`PagedCanvasGestureGate.swift` 等）。
- 主审核对：这不构成“削弱断言”，因为被测对象已删除。但它说明**大型拆分提交的断言总数不能只看 diff 行数**。
- 建议：在 `check-test-plans.py` 的输出中加入“标识 + 断言数”的前后差异，作为审阅项。

### TEST-05 · 仅为测试存在的生产钩子（P2，轻度）

- 生产代码中存在为测试而添加的钩子（例如 `#if DEBUG` 中的 `beforeWrite` 回调，用于故障注入）。
- 这类钩子在故障注入测试中是必要的，问题在于**数量和位置**是否都必要。本轮只轻度核对，未逐个评估。

### TEST-06 · 源码字符串匹配测试与行为测试混杂（P2）

- 部分 Python 测试通过匹配源码字符串来断言行为，例如检查源码中是否含有某个标识符。
- 这类测试能发现“删除了某段代码”，但**不能证明行为正确**。
- 其中 `test_paged_opening_retry.py` 使用手写的参考模型加源码子串匹配，两者都不能证明生产行为正确。
- 建议：把行为断言与结构断言分开标注，结构断言不计入“覆盖”。

### TEST-09 · XCTSkip 与环境依赖（P3）

- 3 个 `XCTSkip` 均为环境门禁，不是失败掩盖。
- `SIMULATOR_UDID` 缺失时测试会跳过。这种跳过在 CI 报告中应当可见，而不是被当作通过。
- 建议：环境缺失时应失败或在报告中显式标注“未运行”。

### TEST-10 · iOS CI 失败的原因无法从近期日志确认（P2，由 P1 下调）

- 初步结论认为近期 iOS 失败与界面准备相关（P1）。**主审认为证据不足，降为 P2**。
- 原因：最近三次失败运行中，`gh run view --log-failed` 没有返回可用的断言信息，因此无法区分产品失败与界面准备失败。
- 历史日志可以分类（58 份，见 CI-04），但近期运行的证据缺失。这意味着**当前的失败分类无法依赖近期数据**。
- 建议：在 CI 中保留每次失败的 `.xcresult` 摘要与首个失败步骤，确保近期日志可用。

### TEST-11 · 测试映射依赖人工登记（P2）

- `ios/ci/pr_tests.py` 把改动映射到测试，依赖人工维护。新增功能若未登记，可能不被任何相关测试覆盖。
- 建议：增加检查，确认每个生产目录至少被一个映射覆盖。

## 六、测试执行成本（来自 CI 数据，见第 08 章）

- 近 100 次 Actions（main 与 PR）：成功 91、失败 4、跳过 5（`gh run list`）。
- 最近 33 次成功的 iOS 运行：执行时长中位数约 29.2 分钟，P95 约 135 分钟（`gh run view` 时间戳）。
- 这些数字说明：**排队时间常常超过执行时间**（见第 08 章），因此减少不必要的运行比缩短单次运行更有效。

## 七、不降低覆盖的提速建议

任务书要求：不得通过删除有效测试、降低断言标准或跳过高风险场景来提速。以下建议符合该要求。

1. **按改动选测，而不是按标签选测**：当前对原生测试驱动脚本的改动会被判为“维护类”而跳过 XCTest（CI-01）。应修正选测规则，而不是放宽跳过。
2. **统一等待辅助函数**（TEST-03）：减少偶发失败与重跑，这是最直接的成本节约。
3. **把 `check-test-plans.py` 变成硬门禁**：它已在多个工作流中运行（如 `checks.yml:82`、`ios.yml:93`、`ios-batch.yml:56`），失败会使对应作业失败。但它不是 `main` 的必需检查（ruleset 中只有说明检查），其结果能否阻止合并，取决于自动合并脚本如何读取检查结果（**未核实**）。应把它列为合并必需检查，并确认自动合并确实读取它。
4. **保留低断言用例**，但给它们标注“结构”或“行为”，让覆盖统计更诚实。
5. **不建议删除任何 IntegrationTests 排除的类**：它们已在其他计划中运行。

## 八、覆盖缺口的优先级

| 优先级 | 缺口 | 理由 |
|---|---|---|
| 1 | 导出 PDF 的像素级或结构级正确性（含旋转页） | 学生把它交给老师，内容错误后果严重（FLOW-01） |
| 2 | 录音与后台暂停的行为测试 | 直接影响“一整节课”的核心承诺（FLOW-03） |
| 3 | 教程按钮名与界面一致性测试 | 新用户第一次导入的主要路径（UX-07） |
| 4 | 撤销入口的生命周期测试（切换对话后的撤销） | 学生找不到撤销入口（AI-01） |
| 5 | 原生性能基准（至少能记录保存耗时与写入字节） | 没有它，任何性能优化都无法验收（PERF-16） |
| 6 | 服务端 Google 删除撤销 | 合规与隐私（SRV-01） |

## 九、值得保留的测试实践

- **故障注入加字节比对**（存储层）：这是最值得复制到其他模块的做法。
- **分层选测**：不同计划对应不同风险层级（核心、笔迹、存储、助教）。
- **离线 smoke 验证真实不可用状态**（网页侧，超出本轮范围，仅记录）。
- **测试名唯一与基线对照**：拆分测试时可以检查覆盖是否丢失。

## 十、未覆盖与限制

- 本轮未运行任何测试，没有覆盖率数据。
- 没有 `.xcresult` 与完整失败日志，漏测率无法通过历史回放测量。
- 逐条精读只做了抽样，TEST-06 中的具体文件判断需要人工复核。
- iOS 测试与网页测试的交叉（如 `tests/assistant/ipad-tutor.mjs` 被原生 CI 调用）未完整核对。
