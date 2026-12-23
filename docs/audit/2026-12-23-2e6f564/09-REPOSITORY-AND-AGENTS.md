# 09 · 仓库组织与 Agent 协作体系（iOS 相关）

基线：`main@2e6f564`。范围：仓库中与 iOS 开发相关的目录、规则、文档与 Skill。网页与服务端的目录结构不在本轮范围（用户指示）。

## 一、结论

1. **仓库的规则文件已经很厚，而且是同一套规则的多份副本。** 新 Agent 要正确接手，需要读约 90 KB 的规则与文档，其中最大的单文件 `docs/macos-runner.md` 达 42 KB。这是可以测量的接手成本，不是感觉上的“太长”。
2. **Mac 调度规则重复出现，且措辞已有差异**（REPO-01、CI-12）。这是最需要收敛的规则问题。
3. **“普通 PR 不改集中日志”的规则与实际提交不一致**（REPO-01）：近 60 天 701 个非合并提交中，250 个（约 36%）修改了 `ios/CHANGELOG.md`。
4. **Skill 体系的职责边界需要整理**：14 个 Skill 中，多个与产品原则重叠，未逐个核对内容。
5. **文档多于代码的增长趋势明显**：`docs/` 下有 24 个 Markdown，`ios/` 顶层有 23 个，局部 `AGENTS.md` 16 个。文档数量本身不是问题，但**同一规则出现在多处，就会产生漂移**。

## 二、规则文件的结构（实测）

| 文件 | 大小 | 作用 | 判断 |
|---|---|---|---|
| `AGENTS.md`（根） | 9.5 KB | 总入口：Mac 测试规则、提交与选测、工作流程、Skill 接入、产品体验任务、PR 规范 | 信息密度高，内容多层嵌套，新读者难以快速定位 |
| `CLAUDE.md`、`GEMINI.md` | 各约 0.3 KB | 只导入 `AGENTS.md`，并重复一段“若工具没有展开引用，先读取……”的说明 | 两份文件的说明文字相同，可以合并为一处说明 |
| `ios/AGENTS.md` | 2.0 KB | iOS 目录的局部规则，大部分内容是指向根规则的链接 | 合理 |
| `ios/MilesWrite/*/AGENTS.md` | 10 个文件 | 各功能目录的局部规则 | 需要核对是否与根规则重复 |
| `docs/macos-runner.md` | **42.4 KB** | Mac 调度的权威说明，根 `AGENTS.md` 将其列为开工必读 | **最大的单文件**；需要拆分为“快速参考”与“详细设计” |
| `docs/testing.md` | 11.7 KB | 测试指南 | 较长，但内容与测试相关 |
| `docs/agent-skills.md` | 5.8 KB | Skill 路由 | 合理 |
| `docs/architecture.md` | 5.6 KB | 功能索引 | 合理，但未全量核对路径（见第 01 章） |
| `docs/changelog.md` | 3.6 KB | 更新说明的写法 | 与实际提交不一致（REPO-01） |
| `PRODUCT_PRINCIPLES.md` | 2.7 KB | 九条产品原则 | 简洁，质量高 |

### 2.1 接手成本的测量

一个新 Agent 按规则开工，最小阅读集合（`AGENTS.md`、`ios/AGENTS.md`、`docs/macos-runner.md`、`docs/parallel-development.md`、`docs/agent-skills.md`、`docs/testing.md`、`docs/development.md`、`docs/architecture.md`、`docs/module-boundaries.md`、`docs/changelog.md`）合计约 **90 KB**。

这还没有包括产品任务要求的 `PRODUCT_PRINCIPLES.md`、`docs/product/USER_JOURNEYS.md`（18.6 KB）与 `docs/product/UX_BACKLOG.md`。

**这意味着**：在任何代码工作开始之前，一个新 Agent 的上下文中已经有相当大的规则负担。规则越多，越容易出现“读了但没有执行”或“读了但与另一份冲突”的情况。

## 三、重复与冲突

### 3.1 Mac 调度规则（REPO-01、CI-12）

同一套规则在以下位置都有描述：

- 根 `AGENTS.md` 的“所有代理共用的 Mac 测试规则”一节；
- `docs/macos-runner.md`（42 KB，权威说明）；
- `docs/parallel-development.md`；
- `ios/AGENTS.md` 与局部规则的引用段落；
- `CLAUDE.md`、`GEMINI.md` 的导入说明。

**问题**：这些描述“措辞已有差异”（审计中的抽样对照）。当某一处更新而其他处未更新时，代理会得到不一致的指令。

**建议**：
1. 建立唯一的权威来源（建议 `docs/macos-runner.md` 作为详细设计，根 `AGENTS.md` 只保留一段“必须遵守的摘要”并链接）；
2. 其他位置只链接，不复述；
3. 增加检查：根 `AGENTS.md` 与权威文件中的关键数字（如 Runner 标签、模拟器数量、并发上限）必须一致。

### 3.2 更新说明的规则与实际（REPO-01）

- `docs/changelog.md` 与根 `AGENTS.md` 都规定：普通 PR 在 `changes/<平台>/` 新增独立条目，**不改集中日志或已归档条目**。
- **实测**：近 60 天 701 个非合并提交中，**250 个**修改了 `ios/CHANGELOG.md`（约 36%）。
- 这可能有两种解释：（a）集中日志由自动化或合并流程写入，文档没有说明；（b）开发者直接编辑集中日志，违反规则。主审无法从仓库数据区分二者，**需要所有者确认**。
- 建议：如果是（a），在文档中写明由哪个流程写入；如果是（b），在 CI 中增加检查，或放宽规则以匹配实践。规则与实践应当一致。

### 3.3 Skill 的职责重叠

`.agents/skills/` 中有 14 个 Skill：

`apple-hig`、`cognitive-load`、`design-qa`、`goodnotebility-ci-engineering`、`independent-quality-review`、`information-architecture`、`interaction-design`、`ipad-performance-energy`、`ipados-product-design`、`note-data-integrity`、`pencilkit-engineering`、`progressive-disclosure`、`smart-defaults`、`ux-audit`。

**观察（未逐个核对内容）**：
- `cognitive-load`、`progressive-disclosure`、`smart-defaults` 与 `PRODUCT_PRINCIPLES.md` 的第 2、3、4 条对应，可能重复；
- `information-architecture`、`interaction-design`、`ipados-product-design`、`ux-audit` 的职责边界可能重叠；
- `ipad-performance-energy` 与 `pencilkit-engineering` 与本审计第 02 章有直接关联，可以作为执行依据。

**建议**：逐个列出 Skill 的触发条件与输出，合并职责重叠的 Skill；为每个 Skill 写明“不负责什么”。

### 3.4 本地化与 Skill 的路由

`docs/agent-skills.md` 是路由文件，决定哪个任务读哪个 Skill。它本身也是一份需要维护的文档。路由与 Skill 的实际触发条件若不一致，代理会读错 Skill。本轮未验证路由表与各 Skill 的触发说明是否一致。

## 四、文档与代码的一致性

| 文档 | 一致性 | 说明 |
|---|---|---|
| `docs/architecture.md` | 部分核对 | 抽查路径存在；未全量核对 |
| `docs/module-boundaries.md` | 未核对 | 本轮未逐条核对 |
| `docs/product/UX_AUDIT.md`、`UX_BACKLOG.md` | 历史文档 | 固定在 `5e174db` 基线，部分结论已过时（见第 13 章） |
| `docs/product/USER_JOURNEYS.md` | 历史文档 | 同上，仍有若干有效的旅程与验收标准 |
| `docs/ios-test-audit.md` | 历史文档 | 固定在 `7ba17b1` 基线；其中“473 条离线方法”与当前 625 个 XCTest 的口径不同，需要区分“离线方法”与“全部测试方法” |
| `ios/README.md` | 部分核对 | 测试与工程说明较准确；Mac 规则部分重复 |

**关于历史文档**：`docs/product/` 与 `docs/ios-test-audit.md` 都固定在旧基线。这些文档本身有价值（如旅程与验收卡），但**不能当作当前事实**。建议在文档头部明确标注“基线”与“最后核对日期”，并在超过一定期限后归档。

## 五、仓库组织

- **顶层目录**：`ios/`、`src/`（网页）、`server/`、`shared/`、`compat/`（旧网页副本）、`tools/`、`tests/`、`docs/`、`changes/`、`.agents/`、`.github/`、`scripts/`、`deploy/`、`public/`、`assets/`。
- **`compat/previous/`** 是旧网页副本，用户可选的“原版渲染”，属于有意设计（网页范围，本轮不评价）。
- **`ios/` 内部**：工程目录、测试目录、字符串表、`CI`（`ios/ci/`）、`NoteOCR/`（含第三方 `sherpa-onnx` 供应商代码）、`StudyWidget/`（小组件）、`TestPlans/`、`MilesWrite.xcodeproj`。
- **`ios/` 顶层文档过多**：23 个 Markdown 文件（如 `NOTEBOOK-TRANSACTIONS.md`、`DRIVE-V2-REPLAY.md`、`RESOURCE-GOVERNOR.md`），其中不少是某一次特定实现的说明。它们应归入 `docs/` 的对应分类，或在完成后归档。
- **生成文件与大资源**：`ios/MilesWrite/Localizable.xcstrings` 等字符串表约 4.1 万行，属于必要的生成源；未发现不必要的生成产物被提交（抽查）。

### 5.1 目录与模块边界

- `docs/module-boundaries.md` 声明了模块边界，但本轮未核对其与实际依赖是否一致。
- 第 01 章的依赖判断显示：`Assistant/` 与 `Canvas/` 之间存在直接调用（如 `CanvasEditing.applyTutor`），这与“助教是独立模块”的直觉不完全一致。

## 六、多代理协作的风险

本项目经历了大量 AI 辅助开发与多代理并行修改。以下是可观察到的协作风险：

1. **规则副本漂移**（第三节）：多个代理读到不同版本的规则。
2. **大型拆分提交**：一次提交改变多个模块（如 `4353f597` 删除多个文件并改动多个模块），评审难以逐一核对。
3. **集中日志的并发写入**：多个 PR 修改同一个 `ios/CHANGELOG.md`，容易产生冲突（REPO-01）。
4. **同一问题的多次修复**：例如 #355、#357、#397 等 Issue 有多次修复痕迹，但没有统一的问题跟踪与关闭标准。
5. **交叉分析工具的局限**：`tools/agents/parallel.py` 与 `health.py` 用于判断交叉，但文档自己说明“可能漏报或误报”（`docs/engineering-health.md`）。

**建议**：
- 规则收敛为单一来源（见第 3.1 节）；
- 大型拆分提交按模块拆分，或者在提交说明中列出每个被删除文件的替代；
- 集中日志改为每个 PR 一个条目文件，合并时自动汇总（这与现有 `changes/` 设计一致，问题在于执行）；
- 建立“问题—修复—验证”的统一跟踪格式。

## 七、值得保留的协作设计

1. **`changes/` 的条目设计**：每个任务一个独立文件，避免并发修改同一文件。这是正确的方向，只需执行一致。
2. **分级的 Mac 调度**（`miles-ci`、`miles-simulator`、`miles-light`、`miles-web`）：职责清楚。
3. **PR 说明的标准模板**：要求区分“改动”与“实际效果”，并标注未经验证的结果为“预期效果”。这一点非常有价值。
4. **“未测”必须列出**：交付规则要求列明未测范围，这是防止误报通过的重要习惯。
5. **产品原则的九条**（`PRODUCT_PRINCIPLES.md`）：简洁、可操作，且明确要求“体验必须经过验证”。

## 八、建议

1. **收敛 Mac 规则为单一权威来源**，其他位置只链接（REPO-01、CI-12）。
2. **拆分 `docs/macos-runner.md`**：快速参考（约 5 KB）与详细设计分开，新 Agent 默认只读快速参考。
3. **核对“集中日志”的实际写入方式**，并让规则与实践一致（REPO-01）。
4. **合并职责重叠的 Skill**，并为每个 Skill 写明触发条件与不负责的范围。
5. **为历史文档加“基线”与“最后核对日期”标注**，超期的归档。
6. **把 `ios/` 顶层的专题文档迁入 `docs/`**，按主题归类。
7. **CLAUDE.md 与 GEMINI.md 的说明合并为一处**，避免两份重复的回退说明。

## 九、未覆盖

- 未逐个核对 14 个 Skill 的内容与触发说明。
- 未核对 `docs/agent-skills.md` 的路由表与 Skill 的实际触发条件是否一致。
- 未核对 `docs/module-boundaries.md` 与实际依赖的一致性。
- 未核对 `ios/MilesWrite/*/AGENTS.md`（10 个）与根规则的重复程度。
- 未评估 `docs/testing.md`（11.7 KB）中各条的执行频率。
