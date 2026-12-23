# 06 · 代码质量与 AI 开发遗留问题（iOS）

基线：`main@2e6f564`。范围：`ios/MilesWrite`、`ios/MilesWriteTests`、`ios/MilesWriteUITests`。

## 一、判断原则

任务书要求：文件长度和代码行数只能作为调查线索，不能单独作为重构理由。因此本章同时给出两类数据：

- **规模**：行数、文件数（静态度量）。
- **变动压力**：近 90 天的非合并提交数（`git log --since=90.days --no-merges`）。这更接近真实维护成本：经常被修改的大文件，才是回归风险的来源。

## 二、规模（实测，静态统计）

| 范围 | 文件数 | 行数 | 说明 |
|---|---|---|---|
| App（`ios/MilesWrite/**/*.swift`） | 201 | 63,303 | 不含字符串表 |
| 单元测试（`ios/MilesWriteTests`） | 85 | 19,207 | |
| UI 测试（`ios/MilesWriteUITests`） | 13 | 2,633 | |
| 字符串表（`ios/**/*.xcstrings`） | — | 约 40,639 | 包含中英文 |
| `func test` 方法 | — | 625 | 单元与 UI 合计 |

按目录的文件数：`Assistant/` 43、`Canvas/` 29、`Sync/` 25、`App/` 22、`Storage/` 20、`Ink/` 18、`Documents/` 17、`Search/` 16、`Settings/` 8、`Journal/` 3。

## 三、大文件与变动压力（实测）

按行数排序的前 15 个文件中，同时列出近 90 天的变更次数。

| 文件 | 行数 | 近 90 天变更提交 | 判断 |
|---|---|---|---|
| `Assistant/AssistantPanel.swift` | 2191 | 55 | **大且高频**：视图、状态与业务逻辑混杂，是最需要拆分的文件 |
| `Sync/CloudAccount.swift` | 1338 | 19 | 大；职责（账户、同步、合并）过多 |
| `Assistant/TutorMistakes.swift` | 1286 | 11 | 大但相对稳定 |
| `Ink/MathGraph.swift` | 1124 | 23 | 图形专用，与学习主路径关系弱 |
| `Assistant/AssistantService.swift` | 1104 | 30 | 助教请求层，频繁变化 |
| `Assistant/QuestionBoard.swift` | 1080 | 21 | 题目本界面 |
| `Ink/GraphStudio.swift` | 1011 | — | 图形编辑 |
| `Documents/DocsRender.swift` | 992 | 20 | 文档渲染，与导出正确性相关（FLOW-01） |
| `Search/SearchIndex.swift` | 985 | — | 搜索索引 |
| `Storage/RecordingSession.swift` | 984 | 22 | 录音会话 |
| `Canvas/CanvasController.swift` | 929 | **98** | **全仓库变动最频繁的文件**：编辑器的状态中心 |
| `Settings/SettingsScreen.swift` | 901 | 24 | 设置入口，与 UX 问题相关 |
| `Assistant/TutorModelSettings.swift` | 860 | — | 助教模型设置 |
| `Assistant/AssistantTools.swift` | 779 | — | 助教工具（含字符串判断，见 CODE-03） |
| `Sync/CloudPanel.swift` | 699 | — | 同步界面 |

另外几个值得注意的文件：

- **`Storage/BoardStore.swift`**：仅 352 行，却在近 90 天有 **44 次**变更。它是数据安全的核心，频繁修改意味着回归风险高。**这需要重点关注**：每次改动都应有对应的存储故障注入测试。
- **`Canvas/CanvasSaving.swift`**：只有 2 次变更，但它是保存路径的入口。低变动也意味着它的设计可能较少被审视，因此仍应作为第 02 章 PERF-01 的首要核查对象。

## 四、代码质量问题

### CODE-01 · 巨型文件与高频变更（P2）

- `AssistantPanel.swift`（2191 行，55 次变更）与 `CanvasController.swift`（929 行，98 次变更）的组合，是本项目最明显的维护压力来源。
- 这不是因为“行数多”，而是因为**状态与逻辑集中在一处，且它们是需求变化最集中的地方**。
- 建议：先拆分“状态与副作用”与“视图”，而不是按行数机械切分。

### CODE-02 · 助教子系统职责过宽（P2）

- `Assistant/` 有 43 个文件，是最大的子系统。
- 助教的撤销凭据（AI-01）存放在视图状态中，而不是画布事务中，说明视图与业务状态边界不清。
- 题目本（`QuestionBoard`、`TutorMistakes`、`QuestionLedger`）与助教界面之间的边界也需要理清。

### CODE-03 · 业务逻辑依赖本地化字符串（P2）

- `Assistant/AssistantTools.swift:676-686`：画板过滤使用本地化显示名（`“画板”`、`“新建画板”`、`"Board"`），意图判断使用固定查询句式。
- 改文案即改行为；切换语言即改行为。
- 这是 UX-05 的代码侧表现。同类写法可能还存在于其他字符串判断中，本轮只完整核对了助教。

### CODE-04 · 同一偏好键在多个文件中声明（P3）

- 全仓库共 88 处 `@AppStorage` 字面量声明，涉及 39 个键。`localOCR` 与 `lowPower` 各在 10 个文件中各自声明；同一键的变量名也不统一（例如 `StudyAccess.swift` 把 `localOCR` 命名为 `ink`，`PerformanceDiagnostics.swift` 命名为 `recognition`）。（主审以 grep 核对，初稿写的是 8 个文件，已更正。）
- 当前默认值一致，但结构上存在漂移风险：一处修改默认值，其他地方不会同步。
- 建议：每个键只声明一次（例如集中到一个 `Preferences` 枚举）。

### CODE-05 · 实验代码随发布构建编译（P3）

- `Storage/NotebookChunkLab.swift`（553 行）是存储实验代码。其中的 actor 定义在发布构建中仍会被编译，但运行时由 `static let enabled = false` 关闭（`#else` 分支）。
- `shadowEnabled` 只在 `#if DEBUG` 中定义，调用处（`App/DeskLifecycle.swift:76-78`）也在 `#if DEBUG` 块内，因此编译正确。
- **风险低**，但属于“实验代码进入发布版”的整洁问题。若实验已完成，应移入测试目标或删除。
- 相比之下，`App/SimulatorLaunch.swift` 整体包在 `#if DEBUG && targetEnvironment(simulator)` 中，处理得当。

### CODE-06 · 死字符串与失效词条（P3）

- `导入本机文件` 在 `FilePanel.xcstrings` 中有词条，但代码只在教程文本中出现（UX-07）。这是疑似失效的词条。
- 建议：建立“教程按钮名”与“界面按钮名”的单一来源，并用测试检查二者一致。

### CODE-07 · 重复的产品入口（P2，与 UX 线共享证据）

- 文字：“添加文字”与文字工具是两套编辑器（UX-08）。
- 题目本：两个界面共用同一个 `TutorMistakeStore`（UX-09）。
- 备份：入口分散于三处以上（UX-04）。
- 这些是**界面层的重复**，底层数据并非重复，因此属于 E 类（底层重复、界面无需变化）或 A 类（真正重复）之间的边界情形。本章不重复描述，详见第 03 章。

## 五、重复代码检测

- **结构近似重复**（实测）：使用近似重复探测脚本（shingle 方法，阈值 >0.35 且至少 40 个 shingle 命中）扫描 306 个 Swift 文件，**0 对**超过阈值。
- **局限**：该脚本只能发现结构相似的代码，**无法发现语义重复**。因此 0 命中不代表没有重复逻辑（例如 UX-08、UX-09 所述的界面层重复就不会被结构检测发现）。
- 本轮未对 iOS 做人工的语义重复审查。这是一项未完成的工作。

## 六、死代码与废弃资源

- 本轮没有使用专门的死代码工具（如未引用符号扫描），因此只能给出有限的判断。
- 已确认的废弃项：`导入本机文件` 词条（CODE-06）。
- 大型拆分提交的影响范围：`4353f597` 删除了 `PagedUndoCoordinator.swift`（176 行），并对 `NotebookChunkLab.swift` 改动 570 行（以删除为主）、对 `BoardStore.swift` 改动 110 行、对 `BoardTests.swift` 改动 666 行。这类提交需要逐项核对被删代码的替代实现。
- 未检查：未使用的图片与资源、未使用的依赖（`Podfile` 中的库是否仍被引用）。

## 七、命名与一致性

- 同一概念多个名称（笔记、画板、笔记本、白板）：见 UX-05 与第 03 章术语表。
- 代码符号与用户文案的差异是允许的（例如代码中大量使用 `NotePages`），但**业务判断不得依赖文案**（CODE-03）。

## 八、AI 辅助开发的遗留痕迹

本项目经历了大量 AI 辅助与多代理并行修改。以下是可观察到的痕迹，但**不能仅凭痕迹认定为问题**：

- 提交标题有相当一部分遵循“【平台】【类型】说明”格式，但也有大量不带标签的标题，格式并不统一。
- 同一功能有多个小修补的痕迹（如 #355、#357 等 Issue 的多次修复），但本轮未逐个验证修复是否互相冲突。
- 大型拆分提交（如 `4353f597`，删除 PagedUndoCoordinator、NotebookChunkLab 大段内容、Python 守卫测试 341 行）在一次提交中改变了多个模块。这类提交的评审成本高，回归风险大，需要按模块逐一核对。

## 九、值得保留的代码质量实践

- **存储代码的注释说明了不变式**（如 `BoardStore` 中关于“检查点通过 rename 替换”的说明），便于后续修改者理解。
- **同步与保存路径的守卫**（generation、subject、CAS）有明确注释。
- **`#if DEBUG` 的使用**：模拟器专用的启动夹具整体包在 DEBUG 中（`App/SimulatorLaunch.swift`），实验代码的发布开关关闭。
- **本地化文案有中英文双语测试**（LocalizationTests）。

## 十、建议的整理顺序

1. **先加测试再拆分**：对 `BoardStore`（44 次变更）和 `CanvasSaving` 的写入路径增加故障注入测试，然后再动结构。
2. **拆分 `AssistantPanel`**：先拆出状态与副作用（如撤销凭据、请求状态），视图随后。
3. **消除字符串判断**（CODE-03），这是 UX-05 的前置条件。
4. **偏好键集中声明**（CODE-04）与**清理失效词条**（CODE-06）：低风险的整理。
5. **实验代码移出发布目标**（CODE-05）：实验完成后执行。

## 十一、未覆盖

- 未运行死代码或未使用依赖的专用工具。
- 未对 `Ink/Graph*`、`Journal/`、`NoteOCR/`（第三方 `sherpa-onnx`）做逐文件审查。
- 未对 iOS 做语义重复的人工审查（见第五节）。
- 变动次数统计只覆盖 90 天，不能代表长期趋势。
