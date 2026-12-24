# 08 · CI/CD、Mac Runner 与合并治理（iOS）

基线：`main@2e6f564`。

## 一、方法与数据

- **只读审计**：通过 `gh api` 读取运行、作业、PR、仓库设置、ruleset 与脱敏后的仓库外自动合并服务日志；本地只读源码。
- **未触发、取消、重跑任何工作流，未修改任何设置或文件**，未在本机或托管机执行依赖安装、编译或测试。
- 原始数据：`notes/ci-data/`（`runs.tsv` 3,007 次运行；`jobs_all.tsv` 2,396 次有作业记录的运行；`prs.tsv` 398 个 PR；`automerge-journal.txt`；58 份失败作业日志）。指标脚本：`notes/scripts/ci_metrics.py`、`ci_metrics2.py`。
- 上述数据不随仓库提交（体积与保留期原因）；证据笔记在 [evidence/ci.md](evidence/ci.md)。

**时间窗口很重要**：Mac 自托管运行器的完整统计只覆盖 2026-12-19 之后的约 3.5 天。此前的 PR 与托管 runner 数据反映的是迁移前的状态。下文每个指标都标明了窗口。

## 二、结论摘要

1. **原生验证本身可靠，但 CI 控制面规模较大。** 控制面约 1.78 万行（YAML 约 2,255、Python 约 14,782、Shell 约 758），约为原生产品 Swift（63,303 行）的 28%。仓库变量 `MILES_*` 在 CI 代码中约出现 40 次，同一件事（选测）至少有四套实现。
2. **快速通道需要按文件收窄（CI-01，已收窄范围）。** 部分原生测试驱动与 CI 控制脚本被列在 `MAINTENANCE` 中（如 `ios/ci/test.sh`、`parallel_gate.py`、`pr_tests.py`、`cached_xcodebuild.py`、`native_slot.py`、`recheck*.py`、`.github/workflows/ios.yml`、`tools/ci/auto_batch.py`、`tools/ci/pr_scope.py`），改动这些文件的 PR 只跑 Python 单元测试，不跑 XCTest，并可被自动合并。**不是所有 CI 脚本都走快速通道**：`ios/ci/package.sh` 被明确排除（`maintenance_only` 与 `test_pr_scope.py:126-133`）；`test_shards.py`、`test_main_simulator.py`、`offline_gate.py`、`ui_split.py`、`full-test-evidence.py`、`main-test-proof.sh` 也在快速通道之外。**未复现实际漏测**，但行为是设计选择，需要所有者确认。
3. **批次与拆分路径的期望用例集合核验已经存在（CI-02 已撤回）。** 复核源码后，`ios/ci/test.sh` 自适应执行由 `parallel_gate.run → stage → validate_log → offline_gate.validate` 逐组核对，变更路径另跑 `pr_tests.py --verify`，全量路径另跑 `offline_gate.record`。串行路径由 `parallel_gate.py` 核验。双机交接还核对每片的分配、并集和计数；两者都校验执行集合与期望集合。`auto_batch.py` 运行 `test.sh full` 并检查 `full-test-evidence`。`record-batch` 的警告只影响回执生成，主线在没有有效回执时会独立重跑全量。未确认新的漏测缺口，CI-02 撤回，详见第四节。
4. **合并闸门比想象中薄（CI-07，已修正）。** `main` 有 ruleset，唯一的必需检查是「简体中文说明检查」，**没有人工审批要求**。仓库外的定时服务每 20 秒运行一次自动合并脚本，使用所有者的凭据。
5. **迁移前存在托管 runner 使用（CI-05，历史问题）。** 2026-12-13 至 12-19 期间 694 个作业在托管 runner 上执行，与文档不符。迁移后 `runs-on` 已改为自托管标签。残留问题是旧分支仍登记 13 个工作流。
6. **真正的等待集中在主 iOS 工作流的原生作业上（CI-03，实测；根因是假设）。** 主工作流的 `simulator` 排队 P90 约 86 分钟（n=158），全部自托管模拟器作业合并口径约 20 分钟（n=426）。`miles-ci` 标签的执行占用约 13%，但按 `docs/macos-runner.md`，所有任务运行在同一台 Apple Silicon Mac 上，标签是调度标签而不是独立机器，单个标签的占用率不能单独证明整台 Mac 的剩余算力。排队数据本身也不能证明根因，准入、串行约定与资源门槛都是待核对假设（T4-8）。
7. **安全基线基本到位（CI-06）。** 外部贡献者 fork 审批为 `all_external_contributors`；所有 `pull_request` 工作流都有 `head.repo == base.repo` 条件；`pull_request_target` 工作流不检出 PR 代码；仓库级 secret 为 0。**残余风险**是任何获得写权限的人或旧分支的 push，都能在 Mac 上执行任意工作流。

## 三、指标

### 3.1 PR 反馈与生命周期（实测）

| 指标 | 样本 | P50 | P90 | P95 |
|---|---|---|---|---|
| 2026-12-19 之后创建的 PR：创建 → 首个 `Goodnotebility iOS` 运行创建 | n=78 | 1.9 分钟 | 207 分钟 | 263 分钟 |
| 同上，`Web, server and shared resources` | 约 89 个 PR 级运行 | 1.4 分钟 | — | — |
| PR 创建 → 合并（全部 384 个已合并 PR） | n=384 | 0.4 小时 | 6.9 小时 | 19.6 小时 |
| PR 创建 → 合并（2026-12-19 之后创建的 PR） | n=101 | 1.2 小时 | 6.2 小时 | 10.9 小时 |

注：P90 为 207 分钟的 PR 多为草稿或长时间未推进，不代表 CI 本身慢。自托管期内 99 个 PR 只有一个头提交，同一 PR 多次触发的浪费很小。

### 3.2 作业排队与执行（实测，自托管期，仅已启动作业）

| 工作流 / 作业 | 排队 P50 / P90 / P95 | 执行 P50 / P90 / P95 | n |
|---|---|---|---|
| iOS / `simulator` | 5 秒 / **86 分钟** / 117 分钟 | 14.2 / 22.8 / 32.4 分钟 | 158 |
| iOS / `verify-device` | 152 秒 / **90 分钟** / 126 分钟 | 4.5 / 6.2 / 6.6 分钟 | 109 |
| iOS / `build` | 4 秒 / 18.7 分钟 / 24 分钟 | 3.0 / 4.9 / 5.9 分钟 | 58 |
| iOS / `ui-ready` | 5.5 秒 / 33.6 分钟 / 38.5 分钟 | 3.3 / 25.7 / 25.8 分钟 | 34 |
| iOS / `ui-peer` | 4 秒 / 27.4 分钟 / 32 分钟 | 6.7 / 8.8 / 9.1 分钟 | 15 |
| iOS / `plan` | 4 秒 / 2.2 分钟 / 3.4 分钟 | 21 / 29 / 37 秒 | 349 |
| iOS / `enqueue` | 6 秒 / 23.8 分钟 / 27 分钟 | 11 / 16 / 18 秒 | 65 |
| 自动批量 / `native` | 4 秒 / 64 分钟 / 78 分钟 | 16.2 / 26 / 40 分钟 | 33 |

**口径与资源映射**：CI 线的 `simulator` 排队 P90 86 分钟，是「Goodnotebility iOS」这一个工作流的数据（n=158）。主审用原脚本复现了该数字（`ci_metrics2.py`，输出 P90 = 5,163 秒）。但如果把所有工作流的自托管模拟器作业合并计算（2026-12-19 之后，n=426），排队 P90 约为 **20 分钟**，P95 约为 74 分钟。

因此：**长尾集中在主 iOS 工作流的模拟器与设备作业上**，这是可靠的结论；“全部模拟器作业的 P90 为 86 分钟”则不成立。报告中应统一使用带口径的表述。

按 `docs/macos-runner.md`，所有任务都运行在同一台 Apple Silicon Mac 上；`miles-ci`、`miles-simulator`、`miles-web`、`miles-light` 等是调度标签，不是彼此独立的机器，同一 runner 也可能匹配多个标签。因此不能把某一标签的占用率当作整台 Mac 的利用率。排队时间本身也不能单独证明等待的根因：它可能来自准入锁、串行约定、内存或设备资源门槛，也可能来自作业调度；这些需要在 T4-8 中结合 `native_slot.py` 的准入日志逐段核对。

### 3.3 runner 占用（实测，自托管期 3.48 天；占用 = 执行秒数 ÷ 窗口）

| 标签 | 作业数 | 占用时间 | 占窗口比例 |
|---|---|---|---|
| `miles-simulator`（一号模拟器槽） | 113 | 28.5 小时 | 34.1% |
| `miles-sim-2`（二号模拟器槽） | 85 | 20.0 小时 | 23.9% |
| `miles-ci`（设备编译与签名，独占） | 167 | 10.5 小时 | 12.6% |
| `miles-light` ×4 合计 | 1,542 | 17.8 小时 | 21.3%（约每台 5%） |
| `miles-web` | 166 | 4.6 小时 | 5.5% |
| `miles-sim-1`（Mac mini 标签） | 22 | 1.7 小时 | 2.1% |

**解读（假设，非结论）**：`miles-ci` 标签只有约 13% 的时间被占用，却出现约 90 分钟的 `verify-device` 排队。由于所有标签共享同一台 Mac，这不能证明整台机器算力空闲；也不能仅凭排队数据断定等待来自准入与串行约定。可能的解释包括准入锁与串行约定、内存与设备资源门槛、标签路由或作业调度。原生类作业至少两台同时运行的时间占窗口的 25.4%（作业级，非界面 XCTest 级），这同样只是调度记录，不是根因证明。

### 3.4 失败与浪费（实测）

- 自托管期内 Goodnotebility iOS、Web 与自动批量三类工作流的失败运行：139 次。按失败步骤：
  - `simulator` 的「Test on iPad simulator」步骤：64 次；
  - `simulator` 无步骤（多为超时或取消后的失败）：15 次；
  - `build` 无步骤：18 次；
  - 自动批量 `select`：25 次；
  - 自动批量 `publish`：14 次；
  - Web `static`：8 次，`verify`：5 次。
- **抽样 58 份 `simulator` 失败日志**，按首个 XCTest 错误分类：
  - **功能断言 31 份**，例如类型不符、撤销未还原、集合不符；
  - **界面准备或元素不可达 14 份**，例如 `Missing or obstructed`、`Failed to get matching snapshot`、键盘焦点丢失；
  - 其余待分类。
- **这一分类依赖历史日志**。近期运行的 `--log-failed` 没有返回可用断言（见 TEST-10），因此“近期失败的主要原因”仍无法确认。

### 3.5 迁移前后（实测）

| 日期 | 托管 runner 执行作业数 | 自托管执行作业数 |
|---|---|---|
| 12-13 | 60 | 0 |
| 12-14 | 95 | 0 |
| 12-15 | 120 | 0 |
| 12-17 | 41 | 0 |
| 12-18 | 269 | 0 |
| 12-19 | 109 | 498 |
| 12-20 至 12-22 | 0 | 742 / 869 / 186 |

托管 runner 的 694 个作业中，包括 248 次“核对六项说明”、182 次 `verify`、179 次 `build`、74 次 `simulator`。迁移后工作流的 `runs-on` 已全部改为 `self-hosted, macOS, ARM64, …`（工作流文件检查确认）。

### 3.6 批次与自动合并（实测加部分推断）

- 自动批量工作流全期：`workflow_run` 成功 290、取消 166、跳过 124、失败 38；`workflow_dispatch` 成功 52；`schedule` 成功 12。
- 批量 `native` 作业实际执行 33 次：成功 25、失败 8；其余 487 次为跳过（未形成批次）。
- 仓库外的自动合并服务日志中：`Squash` 合并 4 次（#417、#418、#419、#435）。每次合并后都核对了 merge commit 的树与父提交。约 3,570 次运行正常结束，1,116 次因 `wait-for-batch` 条件跳过。
- **批次命中率无法精确测量**：批次结果 artifact 的保留期很短。

## 四、发现（CI-xx）

严重度为修正后的结论，完整登记见第 12 章。

### CI-01 · 快速通道跳过原生测试驱动的改动（P1，范围已收窄，未复现）

- **范围说明（按文件收窄）**：并非所有 CI 脚本都走快速通道。`tools/ci/pr_scope.py` 的 `MAINTENANCE` 集合中有不少脚本是**有意**走 `maintenance_only` 快速路径的，例如说明、批次队列和轻量检查相关工具；但其中也包含真正驱动原生测试的脚本与控制面文件。**会绕过原生 XCTest 的受影响文件**包括：
  - `ios/ci/test.sh`、`ios/ci/parallel_gate.py`、`ios/ci/pr_tests.py`、`ios/ci/cached_xcodebuild.py`、`ios/ci/native_slot.py`、`ios/ci/recheck.py`、`ios/ci/recheck_products.py`、`ios/ci/recheck_pair.py`、`ios/ci/warm_dependencies.py`、`ios/ci/pr_impact.py`、`ios/ci/native_membership.py`；
  - `.github/workflows/ios.yml`、`.github/workflows/ios-batch.yml`、`.github/workflows/ios-main-simulator.yml`、`.github/workflows/ios-auto-batch.yml`、`.github/workflows/ios-merge-preview.yml`、`.github/workflows/ios-split-pilot.yml`、`.github/workflows/ios-recheck.yml`、`.github/workflows/checks.yml`；
  - `tools/ci/auto_batch.py`、`tools/ci/pr_scope.py`、`tools/ci/batch_rules.py`、`tools/ci/batch_queue.py`、`tools/ci/integration.py`、`tools/ci/merge_batch.py` 等 CI 判定与协调脚本。
- **不在快速通道内的文件（明确排除）**：`ios/ci/package.sh` 被 `maintenance_only` 与 `tools/ci/test_pr_scope.py:126-133` 明确拒绝；`ios/ci/test_shards.py`、`ios/ci/test_main_simulator.py` 也被排除在通配规则之外；`ios/ci/offline_gate.py`、`ios/ci/ui_split.py`、`ios/ci/full-test-evidence.py`、`ios/ci/main-test-proof.sh` 同样不在快速通道中。
- **现象**：修改上述受影响的原生测试驱动或 CI 判定脚本，会被判为 `maintenance_only`，只跑 Python 单元测试，不跑 XCTest，且可被自动合并。
- **证据**：`tools/ci/pr_scope.py` 的 `MAINTENANCE` / `maintenance_only()` 分类；`tools/ci/test_pr_scope.py:118-133` 断言允许集合，并列出不应进入快速通道的文件（含 `ios/ci/package.sh`、`test_shards.py`、`test_main_simulator.py`、`main-test-proof.sh` 等）；`tools/ci/auto_merge.py:coverage()` 在 `lanes == {"ci"}` 时不要求原生检查。
- **为什么是问题**：测试驱动本身决定了 XCTest 怎样运行。改动驱动却不运行驱动所测的内容，等于跳过验证。
- **需要所有者决定**：保留快速通道的意图合理，但原生驱动与判定脚本的范围需要收窄。
- **建议**：只把上述受影响的原生驱动与判定脚本移出 `MAINTENANCE`，改为至少触发一次模拟器冒烟（`smoke` 八项核心用例）；说明、文档、变更记录和纯夹具脚本可以继续保留快速路径。不要笼统地移除全部 CI 脚本的快速路径，也不要重新实现已有的集合校验（见 CI-02）。
- **验收**：修改任一受影响原生驱动脚本的 PR，都必须有 XCTest 冒烟的运行记录；`test_pr_scope.py` 断言相应更新，且仍拒绝 `package.sh` 等本就不在快速通道的文件。
- **成本**：低。**风险**：低（增加少量排队）。

### CI-02 · 批次用例集合核验（**已撤回**，编号保留）

- **撤回结论**：初稿称“批次通过只依赖 xcresult 汇总，期望用例集合核验是可选的”。复核源码后**不成立**：批次路径已经在测试执行阶段做精确的期望集合与计数核验，`record-batch` 的警告只影响回执生成，不影响批次测试是否覆盖完整清单，也不影响主线的独立全量验证。**未确认任何新的漏测缺口，本项撤回，不建议重新实现已有保护。**
- **已核实的门禁覆盖**：
  - `ios/ci/test.sh`：自适应执行由 `parallel_gate.run → stage → validate_log → offline_gate.validate` 逐组核对，变更路径另跑 `pr_tests.py --verify`，全量路径另跑 `offline_gate.record`。串行路径由 `parallel_gate.py` 核验。双机交接还核对每片的分配、并集和计数。
  - `ios/ci/offline_gate.py`：`validate()` 要求 `sorted(passed + skipped)` 与期望清单完全相等、汇总计数一致，且只允许 `WIDGET` 被跳过；`record` 对全量结果按完整清单校验（复用回执时为 `sample()`），`batch_record` 校验完整清单与输入树。
  - `ios/ci/parallel_gate.py`：`__main__`、`run`、`validate_log` 按 `-only-testing:` 选择器推导期望用例；`validate_log`/`validate` 核对通过数与跳过数；`combine` 要求并集覆盖全部用例、无重叠且计数正确；拆分路径只允许已分配的 peer 用例。
  - `ios/ci/pr_tests.py --verify`：检查每个被选组至少有一个通过行，核心方法全部通过。
  - `tools/ci/auto_batch.py`：`attempt` 运行 `test.sh full`，要求 `full-test-evidence.json` 的提交与当前 SHA 一致、xcresult 为 `Passed` 且 `failedTests == 0`，并校验设备检查；`isolate()` 只返回已验证一起通过的成员。
  - `tools/ci/auto_batch.py` 的 `record-batch`：其异常分支只输出警告；该警告只影响能否生成可复用的批次回执。`offline_gate.fetch` 在没有有效 PR 回执或批次回执时，主线会独立执行全量验证；主线的 `offline_gate` 仍校验完整清单。
- **剩余说明**：回执复用逻辑本身较保守（tree、双亲、工作流、尝试次数均参与匹配）；本轮没有复现错误通过。CI-02 不再作为修复任务。
- **证据**：`ios/ci/test.sh`、`ios/ci/offline_gate.py`、`ios/ci/parallel_gate.py`、`ios/ci/pr_tests.py`、`tools/ci/auto_batch.py`；详见 [evidence/ci.md](evidence/ci.md) 的复核更正。

### CI-03 · 原生串行等待与长尾延迟（P1，实测；根因为待核对假设）

- **数据**：见第三节 3.2 与 3.3。主工作流 `simulator` 排队 P90 约 86 分钟（n=158）；全部自托管模拟器作业合并口径约 20 分钟（n=426）；`verify-device` 约 90 分钟；`miles-ci` 标签占用约 13%。
- **资源映射**：按 `docs/macos-runner.md`，所有任务都在同一台 Apple Silicon Mac 上执行，各标签是调度标签而非独立机器。单个标签的占用率不能独立证明整台 Mac 的剩余算力；排队时间统计也不能单独证明根因。
- **判断（假设）**：等待可能来自准入锁、串行约定、内存或设备资源门槛、标签路由或作业调度。需要 T4-8 读取 `native_slot.py` 的准入日志与 `native-sample` 行后确认，不能仅凭占用率下结论。
- **建议**：先测量各类作业的准入等待原因（锁、依赖、并发上限、资源门槛），再决定调整哪一项。**不建议直接增加 runner**，直到原因明确。
- **验收**：“PR 创建到首个有效反馈”的 P90 有明确的分解与目标，并附每段等待的数据来源。

### CI-04 · 失败中界面准备问题占比不低（P2，由 P1 下调，实测）

- **数据**：58 份历史失败日志中，31 份为功能断言、14 份为界面准备或元素不可达。
- **判断**：界面准备问题占约四分之一，是浪费重跑的主要来源之一，但它不是主要的产品风险。
- **建议**：为界面准备步骤增加明确的失败分类（等待元素超时 / 键盘焦点 / 快照失败），让重跑决策有依据。
- **降级理由**：该比例基于历史日志，且功能断言仍占多数。

### CI-05 · 托管 runner 历史使用与旧分支工作流登记（P1，实测，历史问题）

- **数据**：2026-12-13 至 12-19 期间，694 个作业在名称为“GitHub Actions”的托管 runner 上执行（430 个 `ubuntu-24.04`、254 个带 `xcode-27` 标签、10 个 `ubuntu-latest`）。迁移后 `runs-on` 已改为自托管标签。
- **与文档不符**：`docs/macos-runner.md` 写“所有任务都在同一台 Apple Silicon Mac 上执行”，这与迁移前的实际不一致。
- **未决问题**：`xcode-27` 是否为 GitHub 托管的 macOS 镜像标签，需核对；不能仅凭数据判定为误用。
- **残留**：仓库外的旧分支仍登记 13 个工作流，其中有带 `contents: write` 的发布工作流（`stage-ios-184.yml`、`stage-ios-185.yml` 等）。这些登记已被 GitHub 识别，**其登记状态待核实**。
- **建议**：清理旧分支中的工作流登记；确认所有 `runs-on` 只能是自托管 Mac 标签；核对 `xcode-27` 的来源。
- **验收**：仓库与所有分支的工作流列表与文档一致，所有 `runs-on` 可追溯到自托管标签。

### CI-06 · 公开仓库上的自托管 Mac：控制到位，残余风险高（P1，安全）

- **已到位的控制**：
  - 外部贡献者 fork 审批为 `all_external_contributors`；
  - 所有 `pull_request` 工作流都有 `head.repo == base.repo` 条件；
  - `pull_request_target` 工作流不检出 PR 代码；
  - 仓库级 secret 为 0；
  - 默认 `GITHUB_TOKEN` 权限为只读，`can_approve_pull_request_reviews` 为 false。
- **残余风险**：任何获得写权限的人，或旧分支的 push，都可以在 Mac 上执行任意工作流。这是自托管 runner 在公开仓库上的固有风险，**仓库控制无法完全消除**。
- **建议**：限制谁能 push 到会触发 Mac 工作流的分支；清理旧分支（CI-05）；定期审查 runner 上的凭据范围。
- **需要所有者决定**：写权限的分配方式。

### CI-07 · 合并闸门：必需检查薄弱，自动合并在服务器上（P1，已修正表述）

- **修正**：初步结论称“`main` 无分支保护”。**不准确**。`main` 有一个 ruleset（`合入主分支前检查简体中文说明`，状态为 active），其唯一规则是 `required_status_checks`，要求「简体中文说明检查」通过。
- **实际闸门**：
  - 只要求一项格式检查；
  - **没有人工审批要求**；
  - 没有要求 CODEOWNERS 审查，也没有要求最新提交的审批。
- **自动合并**：仓库外的定时服务每 20 秒运行一次 `auto_merge.py`，使用所有者的凭据访问仓库；该服务以受限的隔离方式部署。
- **证据**：脱敏后的服务配置与日志摘要；ruleset API 的返回；自动合并日志中 4 次合并记录（#417、#418、#419、#435）。逻辑本身有 fail-closed 行为（如 `wait-for-batch`）。
- **风险**：
  - 合并能否发生，取决于仓库外部署的脚本与凭据，而不是仓库中的分支保护；
  - 没有仓库内检查验证仓库外部署的脚本版本与 main 一致（部署副本哈希比对缺失）；
  - 凭据的权限范围偏大，覆盖写入与工作流操作。
- **建议**：
  1. 把合并门禁放进 GitHub 的分支保护或 ruleset，服务只读取检查结果，不替代保护规则；
  2. 为仓库外部署的脚本建立与 main 的哈希比对；
  3. 把凭据改为最小权限的细粒度 token。
- **需要所有者决定**：是否需要人工审批，以及自动合并是否保留。这是产品与治理决策。

### CI-08 · 控制面规模较大（P2）

- 控制面约 1.78 万行（YAML 约 2,255、Python 约 14,782、Shell 约 758），相当于原生产品 Swift（63,303 行）的约 28%；`MILES_*` 变量约 40 次；选测至少四套实现。
- 复杂度本身增加了维护成本，也增加了 CI-01 这类漏测的可能。
- **建议**：先收窄 CI-01 的快速通道范围，再考虑删减（见第六节）。CI-02 已撤回，不作为修复项。

### CI-09 · 自动批量协调器不稳定（P2，实测）

- 自动批量工作流全期失败 38 次，取消 166 次，并有 `publish` 与 `select` 的失败。
- 这些失败的根因分类尚未完成。
- **建议**：先对协调器的失败原因分类，再决定是修复还是简化（见第七节的权衡）。

### CI-10 · 失败与取消占用 runner 时间（P2，实测）

- 自托管期的运行中，取消与失败占据了可观的 runner 时间。
- **建议**：对取消的运行做去重（同一 PR 的新推送应取消旧运行，这一点需核对是否已实现）。

### CI-11 · 一次性与诊断工作流长期残留（P2，实测，数量待核实）

- 旧分支上的一次性发布、构建与诊断工作流（`pr119-*.yml`、`qa-fullsim-once.yml`、`ios-swift6-*.yml`、`mac-mini-readiness.yml` 等）仍被登记。
- 与 CI-05 合并处理。

### CI-12 · 文档与规则重复、变量过多（P3）

- Mac 调度规则在根 `AGENTS.md`、`docs/macos-runner.md` 与局部说明中重复，措辞已有差异。
- `docs/` 中有多份历史排障文档（`ios-*.md`）。
- **建议**：合并为一份权威文档，其他地方只链接。

### CI-13 · 主线推送的原生验证与回执复用（已复核）

主线范围由 `ios.yml` 调用 `pr_scope.py native` 产生。原先对主线必须依赖回执才能触发原生验证的疑虑已排除。[未命中回执](https://github.com/duyufansh2008/Goodnotebility/actions/runs/51383816417)时跑完整回归，631 项通过、1 项跳过。[命中回执](https://github.com/duyufansh2008/Goodnotebility/actions/runs/51402982274)后仍有 8 项通过、1 项跳过，并完成设备验证。[仅维护变更](https://github.com/duyufansh2008/Goodnotebility/actions/runs/51377683112)按选测规则跳过。

| 来源 | 必须拒绝的情形 | 现有证据 |
|---|---|---|
| 独立全量 PR | 合并双亲或树不同、回执来自另一尝试、传递复用 | `test_receipt_non_transitive_and_bound_to_pr_merge`。#455 追加检查回执读取过程中产生的新尝试，尚未观察到实际误复用 |
| 完整原批次 | 错序、缺成员、最终树变化、失败后拆分或缺用例 | `test_only_exact_ordered_final_composition_is_promoted`、`test_producer_needs_real_original_full_evidence` |
| 两者共用 | 工具链、包、完整清单或检出环境不匹配 | `test_main_only_and_changed_dependencies_fail_closed`、`test_checked_out_environment_still_has_to_match` |

补充两轮真实 UI 分片。[第一轮](https://github.com/duyufansh2008/Goodnotebility/actions/runs/51379317068)两组界面 XCTest 实际重叠 326 秒。[第二轮](https://github.com/duyufansh2008/Goodnotebility/actions/runs/51521057759)在认领期内未接单，原模拟器补齐 10 项，重叠 0 秒。交接作业排队与实际测试并行需要分开记录。未据此修改调度或推断收益。

## 五、安全审查（公开仓库与自托管）

| 控制项 | 状态 | 说明 |
|---|---|---|
| fork 审批 | 已到位 | `all_external_contributors` |
| `pull_request` 来源条件 | 已到位 | `head.repo == base.repo` |
| `pull_request_target` | 已到位 | 不检出 PR 代码 |
| 仓库级 secret | 无 | 0 个 |
| 默认 `GITHUB_TOKEN` | 只读 | `can_approve_pull_request_reviews=false` |
| 仓库外自动合并服务凭据 | **偏大** | 自动合并服务的凭据覆盖写入与工作流操作 |
| 旧分支工作流 | **待清理** | 13 个含发布类，仍被登记 |
| 写权限分配 | **需决定** | 任何写权限者都可在 Mac 上执行代码 |
| `run:` 注入面 | 抽样 | 只抽查了部分，未完整审计 |

## 六、复杂度与可删清单（建议，需所有者确认）

| 对象 | 建议 | 理由 |
|---|---|---|
| 远端旧分支的工作流登记（13 个文件） | 归档或删除 | CI-05、CI-11 |
| `stage-ios-184.yml`、`stage-ios-185.yml`、`ios-18x-device*.yml`（分支上） | 归档 | 一次性发布或构建，带 `contents: write` |
| `pr119-*.yml`、`qa-fullsim-once.yml`、`ios-swift6-*.yml`、`ios-widget-swift6-source.yml`、`mac-mini-readiness.yml` | 归档 | 一次性诊断 |
| 自动批次拼批（`batch_rules.py`、`batch_queue.py`、`integration.py`、`merge_batch.py`、`auto_batch.py`、`offline_gate.py` 的批次部分） | **评估**，不立即删除 | 代码量大，协调器有失败；但也有节省 Mac 时间的收益（见第七节） |
| `MILES_*` 变量（约 40 个） | 精简到 5 至 8 个 | CI-08；多数为历史兼容或过渡 |
| `docs/` 中的历史排障文档（`ios-*.md` 多份） | 合并进 `macos-runner.md` 或归档 | CI-12 |
| 仓库外部署的 `auto_merge.py` 副本 | 与 main 哈希比对，保留单一来源 | CI-07 |

## 七、反对意见与权衡（对“删除拼批”的建议）

- **支持删除拼批的理由**：拼批协调器（约 3,000 行以上的 Python 加工作流）是 CI-08、CI-09 的主要来源。历史 `native` 批次只执行 33 次，规模小。如果普通 PR 直接跑全量，排队时间可能会变化（**未测量**）。
- **反对删除的理由**：拼批在多个小改动同时到达时确实节省 Mac 时间。删除拼批会让模拟器排队的长尾进一步变差（当前主工作流已经约 86 分钟）。**在没有测量之前，不能断定删除后净收益为正。**
- **结论**：不应现在删除。应先收窄 CI-01 的快速通道范围，并继续观察 CI-09 的协调器失败，再用一周数据比较“拼批开启”与“关闭”两种情况下的 P50、P90 反馈时间，然后决定。

## 八、目标流水线（建议，供讨论）

```
PR 或 main 推送
  │
  ├─ 改动分类（单一来源，输出：文档 / 网页 / 服务端 / 原生驱动 / 原生应用 / 高风险）
  │
  ├─ 轻量（miles-light ×4）：说明检查、文件校验、差异分类
  │
  ├─ Web（miles-web）：类型检查、构建、浏览器冒烟（仅网页改动）
  │
  ├─ 原生（miles-simulator ×2 + miles-ci）
  │     ├─ 原生驱动改动或原生应用改动 → 编译 + 冒烟（八项核心用例）
  │     ├─ 普通应用改动 → 编译 + 关联套件（按分类表）
  │     └─ 高风险或发布 → 全量 + 未签名设备验证
  │
  ├─ 判定：期望集合 == 执行集合 且 failedTests == 0（同一函数，fail-closed）
  │
  └─ 合并：分支保护要求上述检查；自动合并服务只读取检查结果，不替代保护规则
```

与当前状态的差异：

- CI-01：受影响的原生驱动与判定脚本移出快速通道，必须跑冒烟；说明与文档类脚本保留快速路径；
- CI-02：已撤回；当前 `offline_gate.py`、`parallel_gate.py` 与 `auto_batch.py` 已有期望集合与计数校验，目标是保持这些保护不退化；
- CI-07：合并门禁放进 GitHub 的分支保护，服务只读取结果；
- 拼批作为可选项，待数据决定。

**注意**：本流水线是建议，不是已验证的设计。它的收益与风险都需要在真实运行中测量。

## 九、值得保留的设计

1. **自动合并的 fail-closed 行为**：`wait-for-batch` 等条件不满足时跳过，而不是强行合并。
2. **合并后的树核对**：每次自动合并后核对 merge commit 的树与父提交。
3. **fork 与 `pull_request_target` 的保守处理**：不检出外部代码，不暴露仓库 secret。
4. **默认 `GITHUB_TOKEN` 只读**，且不能批准 PR。
5. **专用 Mac 的标签分工**（`miles-ci` 负责设备编译与签名，`miles-light` 分担轻量任务）：职责清楚；标签共享同一台 Mac，单个标签的利用率不能用来判断整台机器是否瓶颈。
6. **“核对六项说明”**等轻量检查在托管 runner 时代就已存在，迁移后仍保留，说明团队对成本的意识。

## 十、未覆盖范围

- 批次命中率无法精确测量（artifact 保留期短）。
- CI-01 未复现，仅有源码与测试断言的证据。
- CI-02 已撤回：已核对 `test.sh`、`offline_gate.py`、`parallel_gate.py`、`pr_tests.py` 与 `auto_batch.py` 的集合校验；未做隔离注入实验。
- CI-03 的根因为待核对假设，未逐个核对准入锁的实现。
- `xcode-27` 标签的来源未核实。
- 旧分支工作流的登记状态未逐个核实。
- 只抽查了 `run:` 注入面，未完整审计。
- 本轮没有运行任何工作流，所有“通过”的结论都不成立于本轮。
