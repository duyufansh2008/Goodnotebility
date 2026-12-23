# CI / Mac Runner / 开发流程审计（任务书 4.8）

基线：`main@2e6f564fce4ed88f3f224c7fcbb8cf37a3b333b2`（2026-12-23 07:37 +08）
方法：只读。`gh api` 读取运行、作业、PR、仓库设置、systemd 日志和失败作业日志；本地只读源码。未触发、取消、重跑任何工作流，未修改任何文件或设置，未在本机或托管机执行测试、依赖安装或编译。
原始数据：`notes/ci-data/`（`runs.tsv` 3007 次运行、`jobs_all.tsv` 2396 次有作业记录的运行、`prs.tsv` 398 个 PR、`automerge-journal.txt`、`logs/` 58 份失败作业日志）。指标脚本：`notes/scripts/ci_metrics.py`、`ci_metrics2.py`。

---

## 0. 结论摘要

1. **原生验证的主体是可靠的，但 CI 控制面本身已经过度复杂。** CI 控制面约 17,500 行（YAML 2,213 + Python 14,494 + Shell 758），相当于原生产品 Swift（63,303 行）的 28%，超过全部 XCTest（21,840 行）。其中 Python 测试 6,966 行。仓库变量 `MILES_*` 在 CI 代码中出现 40 个，同一件事（选测）有至少四套实现。
2. **最大的漏测面是「CI 快速通道」。** 修改 `ios/ci/test.sh`、`parallel_gate.py`、`pr_tests.py`、`cached_xcodebuild.py`、`.github/workflows/ios.yml` 等原生测试驱动，会被判为 `maintenance_only`，只跑 Python 单元测试，不跑任何 XCTest，且可被自动合并（CI-01）。测试本身断言了这一行为。
3. **批次「通过」的判定与「完整用例集合」核验是分离的。** 批次状态写「离线回归与设备验证通过」只依据 xcresult 汇总（`Passed` 且 `failedTests==0`）；期望用例集合的核验放在失败只会打印警告的回执步骤里（CI-02）。
4. **真实等待主要在原生设备/模拟器上。** 自托管期（2026-12-19 之后）`simulator` 作业排队 P50 5 秒、P90 约 86 分钟；`verify-device` P90 约 90 分钟。与此同时 `miles-ci` 的执行占用仅约 13%。这更像调度/准入造成的串行等待，而不是机器数量不足（CI-03）。
5. **失败主要来自原生界面测试。** 自托管期 139 次失败运行中，64 次在「Test on iPad simulator」步骤失败。抽样 58 份日志：31 份是功能断言，14 份是界面元素被遮挡或找不到（界面准备问题），13 份没有 XCTest 错误行（CI-04）。
6. **文档与历史不一致。** `docs/macos-runner.md` 写「所有任务都在同一台 Apple Silicon Mac 上执行」。实际 2026-12-13 至 12-19 之间有 694 次作业在 GitHub 托管 runner（`runs-on: xcode-27` / `ubuntu-latest`）上真实执行（CI-05）。仓库外还残留 13 个只存在于旧分支、却已被 GitHub 登记的工作流，其中有带 `contents: write` 的发布工作流（CI-05、CI-11）。
7. **合并闸门实际由服务器上的 systemd 定时器和 `MILES_AUTO_MERGE=true` 决定。** main 没有分支保护，唯一 ruleset 只要求「简体中文说明检查」。自动合并每 20 秒轮询一次，`auto_merge.py` 以所有者的 `gh` 登录（scope 含 `repo`、`workflow`）执行。该服务已合并 4 个 PR（#417、#418、#419、#435），逻辑本身有 fail-closed 行为，但没有任何仓库内检查验证这个服务的部署版本与 main 一致（CI-07）。
8. **公开仓库上的自托管 Mac 风险控制基本到位，但残余风险仍高。** 外部贡献者 fork 审批为 `all_external_contributors`，所有 `pull_request` 工作流都有 `head.repo == base.repo` 条件，`pull_request_target` 工作流不检出 PR 代码，仓库级 secret 为 0。残余风险是任何获得写权限的人或旧分支 push 都能在 Mac 上执行任意工作流（CI-06）。

**最值得先做的三件事（不改变产品行为）**：
- 把 `test.sh`、`parallel_gate.py`、`pr_tests.py`、`cached_xcodebuild.py`、`package.sh`、`ios.yml` 从快速通道移出，至少跑一次模拟器冒烟（CI-01）。
- 让批次判定直接依赖 `validate()` 的「执行集合 == 期望集合」，回执步骤不再只是警告（CI-02）。
- 清理远端 432 个分支中的历史工作流登记，确认所有 `runs-on` 只能是自托管 Mac 标签；给自动合并服务换成最小权限的 token 并把部署版本纳入仓库检查（CI-05、CI-06、CI-07）。

---

## 1. 样本与时间窗口

| 项目 | 数值 | 说明 |
|---|---|---|
| 运行记录 | 3,007 次，2026-12-13 02:53 → 2026-12-22 23:37 UTC | 全部运行列表分页获取 |
| 有作业记录的运行 | 2,396 个（分布在 2,577 个所选运行中，181 个无作业记录） | 无作业记录多为排队阶段取消或 `if` 跳过 |
| PR | 398 个（384 已合并，14 关闭未合并），创建于 2026-12-10 之后 | `gh api pulls?state=all` |
| 自托管 Mac 期 | 2026-12-19 12:00 UTC 之后，约 3.5 天 | 首次全部作业落在 `miles-*` 标签的时间 |
| 失败日志抽样 | 58 份 `simulator` 作业日志，另 25 份 `select`、14 份 `publish`、8 份 `native` 的步骤级信息 | 日志仅取失败作业 |
| 运行 attempt>1 | 39 次 | 集中在 `Goodnotebility iOS`（18）、`Web…`（10） |

限制：
- 作业 `created_at` 经抽样验证，是作业变为可执行的时刻（例如 `ui-peer` 恰在 `verify-device` 完成后创建），因此「created→started」是真实的 runner 等待，不是依赖等待。
- 作业列表 API 默认只返回最新 attempt，重跑的历史 attempt 耗时未计入。
- 没有步骤级耗时的完整数据，因此「界面 XCTest 实际重叠秒数」无法精确给出，下文第 2 节的重叠数字是作业级的。
- 批次命中率、因主线变化而作废的验证数量无法从 API 完整还原（`ios-verdict-v1` 等 artifact 只保留 3–7 天）。下文只给出能确认的计数。

---

## 2. 指标表

证据等级：**实测**（来自 API 时间戳或日志计数）；**推断**（由实测和源码推出，未直接测得）。

### 2.1 PR 到首次反馈与生命周期（实测）

| 指标 | 样本 | P50 | P90 | P95 |
|---|---|---|---|---|
| 2026-12-19 后创建的 PR：创建 → 首个 `Goodnotebility iOS` 运行创建 | n=78 | 1.9 分钟 | 207 分钟 | 263 分钟 |
| 同上，`Web, server and shared resources` | 约 89 个 PR 级运行 | 1.4 分钟 | — | — |
| PR 创建 → 合并（全部 384 个已合并 PR） | n=384 | 0.4 小时 | 6.9 小时 | 19.6 小时 |
| PR 创建 → 合并（2026-12-19 后创建的 PR） | n=101 | 1.2 小时 | 6.2 小时 | 10.9 小时 |

注：P90 为 207 分钟的 PR 多为草稿或长时间未推进，不代表 CI 本身慢。自托管期 99 个 PR 只有一个头提交，说明基本没有多次推送，因此「同一 PR 多次触发」的浪费很小。

### 2.2 作业排队与执行（实测，自托管期，仅已启动作业）

| 工作流 / 作业 | 排队 P50 / P90 / P95 | 执行 P50 / P90 / P95 | n |
|---|---|---|---|
| iOS / `simulator` | 5 秒 / **86 分钟** / 117 分钟 | 14.2 分钟 / 22.8 分钟 / 32.4 分钟 | 158 |
| iOS / `verify-device` | 152 秒 / **90 分钟** / 126 分钟 | 4.5 分钟 / 6.2 分钟 / 6.6 分钟 | 109 |
| iOS / `build` | 4 秒 / 18.7 分钟 / 24 分钟 | 3.0 分钟 / 4.9 分钟 / 5.9 分钟 | 58 |
| iOS / `ui-ready` | 5.5 秒 / 33.6 分钟 / 38.5 分钟 | 3.3 分钟 / 25.7 分钟 / 25.8 分钟 | 34 |
| iOS / `ui-peer` | 4 秒 / 27.4 分钟 / 32 分钟 | 6.7 分钟 / 8.8 分钟 / 9.1 分钟 | 15 |
| iOS / `plan` | 4 秒 / 2.2 分钟 / 3.4 分钟 | 21 秒 / 29 秒 / 37 秒 | 349 |
| iOS / `enqueue` | 6 秒 / 23.8 分钟 / 27 分钟 | 11 秒 / 16 秒 / 18 秒 | 65 |
| 自动批量 / `native` | 4 秒 / 64 分钟 / 78 分钟 | 16.2 分钟 / 26 分钟 / 40 分钟 | 33 |
| 自动批量 / `select` | 4 秒 / 26 秒 / 64 秒 | 19 秒 / 53 秒 / 64 秒 | 389 |
| Web / `verify` | 4 秒 / 2.8 分钟 / 4.9 分钟 | 61.5 秒 / 215 秒 / 231 秒 | 164 |
| Web / `static` | 4 秒 / 2.3 分钟 / 3.8 分钟 | 48 秒 / 99 秒 / 132 秒 | 262 |
| 核对合并请求说明 | 4 秒 / 3.4 分钟 / 31 分钟 | 16 秒 / 20 秒 / 22 秒 | 396 |

### 2.3 runner 占用（实测，自托管期 3.48 天；占用 = 执行秒数 ÷ 窗口）

| 标签 | 作业数 | 占用时间 | 占窗口比例 |
|---|---|---|---|
| `miles-simulator`（一号模拟器槽） | 113 | 28.5 小时 | 34.1% |
| `miles-sim-2`（二号模拟器槽） | 85 | 20.0 小时 | 23.9% |
| `miles-ci`（Mac mini，设备编译/签名独占） | 167 | 10.5 小时 | 12.6% |
| `miles-light` ×4 合计 | 1,542 | 17.8 小时 | 21.3%（约每台 5%） |
| `miles-web` | 166 | 4.6 小时 | 5.5% |
| `miles-sim-1`（Mac mini 标签） | 22 | 1.7 小时 | 2.1% |

解读（推断）：`miles-ci` 只有约 13% 的时间被占用，却出现 90 分钟级的 `verify-device` 排队。这说明等待主要来自**准入和串行约定**（同一台机器上设备编译、模拟器、签名之间的锁与资源门槛，以及 `MILES_SERIAL`/`MILES_SIM_POOL` 组合），而不是 runner 数量不足。需要结合 `ios/ci/native_slot.py` 与 `ios/ci/parallel_gate.py` 的准入日志确认，本次未做。

原生类作业（`miles-ci` + `miles-simulator` + `miles-sim-1/2`）**至少两台同时运行**的时间占窗口的 25.4%（作业级，非界面 XCTest 级）。

### 2.4 失败与浪费（实测）

- 自托管期 Goodnotebility iOS / Web / 自动批量三类工作流的失败运行：139 次。按失败步骤：
  - `simulator` / 「Test on iPad simulator」：64 次
  - `simulator` 无步骤（多为超时或取消后的失败）：15 次
  - `build` 无步骤：18 次
  - 自动批量 `select`：25 次（`batch_queue.py select` 与 `integration.py select` 合计，失败的运行数）
  - 自动批量 `publish`：14 次
  - Web `static`（脚本夹具验证）：8 次，`verify`（`bun run test:smoke`）：5 次
- 抽样 58 份 `simulator` 失败日志（每份按首个 XCTest 错误分类）：
  - 功能断言 31 份，例如 `SelectedPDFInkError` 类型不符、Command-Z 未还原、`XCTAssertEqual` 集合不符；
  - 界面准备/元素不可达 14 份（`Missing or obstructed`、`Failed to get matching snapshot`、键盘焦点丢失）；
  - 无 XCTest 错误行 13 份（需要 xcresult 才能进一步归类）。
- 自托管期作业执行秒数：成功 65.2 小时（约 62%），失败 15.2 小时，取消 25.5 小时。失败加取消约占 38%。取消中包含同一 PR 新提交的正常替换，因此 38% 是上限，不全是浪费。
- 历史失败时长较长的作业：`simulator` 失败执行 P50 约 14 分钟，失败后整轮重跑通常需要重新排队。

### 2.5 迁移前后（实测）

| 日期 | 托管 runner 执行作业数 | 自托管执行作业数 |
|---|---|---|
| 12-13 | 60 | 0 |
| 12-14 | 95 | 0 |
| 12-15 | 120 | 0 |
| 12-17 | 41 | 0 |
| 12-18 | 269 | 0 |
| 12-19 | 109 | 498 |
| 12-20 至 12-22 | 0 | 742 / 869 / 186 |

托管 runner 执行中包括 248 次「核对六项说明」、182 次 `verify`、179 次 `build`、74 次 `simulator`。迁移后 `runs-on` 已全部改为 `self-hosted, macOS, ARM64, …`（以下工作流文件检查确认）。

### 2.6 批次与自动合并（实测 + 部分推断）

- 自动批量工作流全期结论：`workflow_run` 成功 290，取消 166，跳过 124，失败 38；`workflow_dispatch` 成功 52；`schedule` 成功 12。
- 批量 `native` 作业实际执行 33 次：成功 25，失败 8。其余 487 次为跳过（未形成批次）。
- 自动合并服务（systemd）：journal 中 `Squash` 4 次（#417、#419、#418、#435），每次合并后都核对了 merge commit 的树与父提交。其余约 3,570 次运行为正常结束，1,116 次因 `wait-for-batch` 条件跳过，4 次 Traceback（`artifact, = …` 解包失败，属于 fail-closed，不合并）。
- 批次命中率（多少 PR 经批次合入）：**无法精确测量**，因为批次结果 artifact 保留期很短。

---

## 3. 发现清单（CI-xx）

字段说明：严重程度 P0–P3；证据状态取自任务书六类；位置为文件:行号（以基线 `2e6f564` 为准）。

### CI-01　CI 快速通道会跳过原生测试驱动的改动（P1）

- **模块**：`tools/ci/pr_scope.py`、`tools/ci/auto_merge.py`、`ios/ci/test.sh`、`ios/ci/parallel_gate.py`、`ios/ci/pr_tests.py`、`ios/ci/cached_xcodebuild.py`、`.github/workflows/ios.yml`
- **证据状态**：已由源码和完整调用链确认；测试断言该行为（`tools/ci/test_pr_scope.py:118-136`）。**未复现**真实漏测案例。
- **现象**：
  - `pr_scope.py:76-94` 的 `maintenance_only()` 把以下文件列为 `MAINTENANCE`：`ios/ci/test.sh`、`ios/ci/parallel_gate.py`、`ios/ci/pr_tests.py`、`ios/ci/cached_xcodebuild.py`、`ios/ci/recheck.py`、`ios/ci/recheck_pair.py`、`ios/ci/native_slot.py`、`ios/ci/pr_impact.py`、`ios/ci/test.sh`、`ios/ci/warm_dependencies.py`、`.github/workflows/ios.yml`、`.github/workflows/ios-*.yml` 等。
  - `pr_scope.py:176-180`：`fast` 时 `lanes = {"ci"}`，于是原生 `simulator`、`device` 通道关闭。
  - `pr_scope.py:193-195`：`fast` 时只提示「跳过应用编译、模拟器和浏览器」。
  - `tools/ci/test_pr_scope.py:118-136` 明确断言这些文件可以走快速通道。
  - `auto_merge.py:coverage()` 在 `lanes == {"ci"}` 时对原生检查不要求（`device not in lanes` 直接满足），因此这类 PR 只要 `static`、`plan` 等通过即可自动合并（默认 5 分钟静置）。
  - main 推送同样计算 `fast`（`pr_scope.py:176`），因此直接推送到 main 的同类改动也不跑 XCTest。
- **影响**：修改测试入口、选测逻辑、缓存和分片逻辑的 PR 可以不经任何 XCTest 合入。这些脚本决定哪些测试跑、结果怎样写入证据。错误会在下一个产品 PR 才暴露，且表现为「测试被跳过但仍然通过」。
- **反证（我考虑过的）**：`ios/ci/test_*.py` 通过 `checks.yml:92-94` 运行，覆盖了 `parallel_gate.py`、`pr_tests.py` 等的 Python 逻辑；`test.sh` 在 `test_lanes.py` 等处有引用。但 `test.sh` 本身是 bash，主体逻辑（模拟器创建、结果包、`MILES_UI_BASE` 等）没有被任何可执行测试直接驱动。因此「有单元测试」不能证明这些脚本的行为。
- **根本原因**：为了节省 Mac 资源把「CI 配置」和「测试执行器」归为同一类。
- **建议**：
  1. 把 `test.sh`、`parallel_gate.py`、`pr_tests.py`、`cached_xcodebuild.py`、`native_slot.py`、`recheck*.py`、`package.sh`、`ios.yml`、`ios-*.yml` 移出 `MAINTENANCE`，改为至少触发 `simulator` 冒烟（`smoke` 八项核心用例）。
  2. 快速通道只保留文档、`.github` 的非执行元数据、`changes/` 说明和 CI 夹具（`tools/ci/test_*.py`）。
  3. 同步修改 `test_pr_scope.py:118-136` 的断言。
- **可替代方案**：保留快速通道，但要求 `auto_merge.coverage()` 在 `ci` 通道改动包含可执行驱动时强制等待 `simulator` 冒烟。
- **预期收益**：消除一类确定的漏测路径。
- **实施成本**：低。每次改动多一次模拟器冒烟（约 15–25 分钟，且依赖排队）。
- **回归风险**：低。
- **验收标准**：提交只修改 `ios/ci/test.sh` 的 PR 必须产生 `simulator` 作业并执行冒烟；`test_pr_scope.py` 断言相应更新。
- **证据可信度**：高（源码和测试断言直接可见）。

### CI-02　批次「通过」只依赖 xcresult 汇总，期望用例集合的核验是可选的（P1）

- **模块**：`tools/ci/auto_batch.py`、`ios/ci/full-test-evidence.py`、`ios/ci/offline_gate.py`、`tools/ci/integration.py`
- **证据状态**：已由源码确认。**未复现**错误通过。
- **现象**：
  - `auto_batch.py:237-238`：`run` 接受结果的条件是 `result == "Passed"` 且 `failedTests == 0`。它不检查 `passedTests > 0`，不检查 `skippedTests`，也不读取 `full-test-evidence.py` 写出的 `distinctPassedXCTestCasesObserved`。
  - `integration.py:283-310` 的 `publish()` 只依据 `verdict` 写「离线回归与设备验证通过」。
  - `auto_batch.py` 之后才调用 `offline_gate.py record-batch`；其 `validate()`（`offline_gate.py:41-52`）才核对「执行集合 == 期望集合」、计数和无意外跳过。若失败，`batch_record()` 的异常分支只输出 `::warning::`（`offline_gate.py:184-185`）和一句说明，批次结果不变。
  - 对比：拆分路径 `parallel_gate.py:398-409` 有 `seen == cases` 的强校验，两条路径标准不一致。
- **影响**：如果某次 `xcodebuild` 因为过滤或测试计划错误只执行了部分用例，但汇总仍显示 `Passed`，批次会被标为通过并可以进入自动合并。`check-test-plans.py` 做了静态检查，降低了这种风险，但没有运行时校验。
- **根本原因**：「回执」被设计为复用依据（给主线跳过全量），却被放在判定之后作为尽力而为的步骤。
- **建议**：把 `validate()` 的集合和计数核对移入 `auto_batch.run()` 的判定，失败即判定为失败，不依赖回执步骤。`publish()` 只接受已通过该核对的结果。
- **可替代方案**：保留现状，但把 `record-batch` 失败时的状态改为「待主线全量」，并阻止自动合并读取该批次的通过状态。
- **预期收益**：批次通过的含义与拆分路径一致。
- **实施成本**：低到中。
- **回归风险**：低。可能增加少量误判失败（需要看日志才能判断），但这正是 fail-closed 所期望的。
- **验收标准**：人为（在隔离测试中）让期望集合多一个用例时，批次不得发布通过状态。
- **证据可信度**：高（源码）；风险发生概率：未知。

### CI-03　原生串行等待造成长尾延迟（P1，实测）

- **模块**：`.github/workflows/ios.yml`、`ios-auto-batch.yml`、`ios/ci/native_slot.py`、`ios/ci/parallel_gate.py`、`tools/ci/mac-cache.sh`
- **证据状态**：排队与执行时长实测（2.2 节）；根因为推断，需要准入日志确认。
- **现象**：
  - `simulator` 排队 P90 86 分钟，`verify-device` 排队 P90 90 分钟，`ui-ready` 排队 P90 34 分钟。
  - 同期 `miles-ci` 只占用约 13%，两台模拟器合计约 58%。
  - `verify-device` 固定在 `miles-ci`（`ios.yml` 约 L324、L355），与模拟器、签名、发布共用同一台机器。
- **影响**：一个标准原生 PR 的端到端反馈在队列繁忙时可达 1.5–2 小时，但单独执行只需约 20–25 分钟（`plan` 21 秒 + `simulator` 14 分钟 + `verify-device` 4.5 分钟的并行执行）。开发者会在等待中切换上下文，并倾向于不断推送而产生更多作废验证。
- **根本原因（推断）**：
  1. 两台模拟器 + 一台设备机的硬编码映射，加上串行准入（`MILES_SERIAL`、`MILES_SIM_POOL`、`MILES_SHARED_SIM`、`MILES_PIN_SIM` 等组合），让一个作业的等待可能来自另一个不相关作业的锁。
  2. 同一 PR 的 `simulator` 与 `verify-device` 同时入队，但设备编译受内存准入约束（`parallel_gate.py` 中 `device_capacity`）。
- **建议**：先在一个窗口内采集 `native_slot.py` 的准入日志和 `native-sample` 行，确认等待发生在哪个锁或资源门槛上。之后再决定是否减少设备编译、把设备验证与模拟器合并到同一台机器的串行队列，或放宽内存准入。
- **可替代方案**：把 `verify-device` 改为只在批次和发布前运行，常规 PR 只跑 `build` 编译检查。但这会减少设备构建的覆盖，需要产品侧同意。
- **预期收益**：若能把 `simulator` 排队 P90 降到 10 分钟以内，PR 反馈 P90 可以显著下降（需要实测验证）。
- **实施成本**：中（需要调度实验）。
- **回归风险**：中。
- **验收标准**：在相同提交和相同负载下，比较 P50/P90 排队时间，并保留 `native-sample` 日志。
- **证据可信度**：排队时间实测高；根因推断中。

### CI-04　原生界面测试失败中有大量界面准备问题（P1，实测）

- **模块**：`ios/MilesWriteUITests/`（`WritingTests`、`SettingsNavigationTests`、`HomeTests`）、`ios/ci/ui_split.py`、`ios/ci/test.sh`
- **证据状态**：实测（58 份日志，首个 XCTest 错误分类）。
- **现象**：
  - 日志中出现最多的失败用例类为 `WritingTests`（26 行）、`SettingsNavigationTests`（11）、`HomeTests`（9）、`BoardTests`（6）（按日志行计数，非去重用例数）。
  - 14 份属于界面准备问题：`Missing or obstructed: "pencil"`、`Failed to get matching snapshot`、`Failed to synthesize event: … keyboard focus`、`Text tap … editor exists=false`。
  - 日志里有大量 `Check for interrupting elements affecting …`（每份数百行），说明系统弹窗/遮挡检查频繁触发。
  - 31 份属于功能断言，例如 `SelectedPDFInkError.unsupportedPlacement` 与期望的 `stale` 不一致、Command-Z 未恢复原值、`Expected N strokes`。这些看起来是真实的产品或测试逻辑问题，应当保留。
- **影响**：界面准备失败会占用整段模拟器时间并触发重跑（`docs/macos-runner.md` 也承认「界面准备失败」需要先判断）。`ios/ci/ui_split.py` 的分片也会放大这种失败的代价。
- **根本原因（推断）**：UI 测试依赖固定元素查询和系统弹窗状态，部分用例对键盘、焦点和遮挡的假设不稳定。
- **建议**：
  1. 对 14 份界面准备失败做分类统计，找出前 5 个触发用例，给出稳定的等待条件（而非固定 sleep；本次未发现固定 `sleep` 出现在 UI 测试中，需要复核）。
  2. 对 31 份功能断言失败的用例不要削弱断言，单独定位产品问题（`SelectedPDFInkError` 路径与 PDF 批注相关，属于 P0/P1 产品侧，应转给产品测试负责人）。
- **可替代方案**：把界面准备失败自动标记为「可重试一次」，但这会掩盖 flaky 原因，不推荐。
- **预期收益**：降低重跑成本，确认哪些失败是真实回归。
- **实施成本**：中。
- **回归风险**：低（只读分析）。
- **验收标准**：界面准备失败率下降，且 `SelectedPDFInkError` 类失败有明确结论。
- **证据可信度**：高（分类实测，样本 58）；原因分析中。

### CI-05　历史托管 runner 使用与旧分支工作流登记（P1，实测 + 源码）

- **模块**：远端 432 个分支、`.github/workflows/`、仓库 Actions 工作流登记
- **证据状态**：实测（API、远端分支树）；已源码确认。
- **现象**：
  - 2026-12-13 至 12-19 之间 694 次作业在 `GitHub Actions <编号>` 托管 runner 上真实执行（2.5 节）。这与 `docs/macos-runner.md` 的「所有任务都在同一台 Mac 上执行」冲突，且文档未说明这段历史。
  - 远端 432 个分支中，有 13 个工作流文件只存在于旧分支（主线 15 个，登记共 31 个）（如 `ci/ios-184-final-device`、`engineering/ios-187-device-only`、`qa/pr119-debug-651f25b`、`qa/full-sim-ad3314630`、`ci/apple-sdk-check/swift6-modules-…`、`ci/mac-mini-runner-pilot`）。GitHub 把它们登记为仓库工作流，列表中可见 31 个。
  - 这些旧工作流多数 `runs-on: xcode-27`（托管 macOS 标签）或 `ubuntu-latest`；`stage-ios-184.yml` 与 `stage-ios-185.yml` 有 `contents: write`。
  - 触发条件是 `push` 到对应分支（路径过滤或分支名过滤），所以需要有写权限的人推送这些分支。
- **影响**：
  - 违反仓库规则「依赖、编译、测试、模拟器和打包只在专用 Mac 执行」的文字要求（尽管当前 main 上的工作流已全部改为自托管）。
  - 旧分支重新推送会在托管 runner 上跑旧代码，`AGENTS.md` 也警告过这一点，但仍然没有工具阻止。
  - 432 个分支本身是维护负担，新 Agent 很容易基于旧分支开工。
- **根本原因**：每次一次性诊断、版本构建、QA 都用一个新分支和一个新工作流文件，之后不清理。
- **建议**：
  1. 归档或删除已合并或已放弃的分支（先列清单，由所有者确认；不要在本轮执行）。
  2. 对仍需保留的工作流，统一要求 `runs-on` 只能是自托管标签，用一个 CI 检查拒绝托管标签（`actionlint` 配置可承担此职责，`.github/actionlint.yaml` 已存在）。
  3. 发布类工作流（`stage-ios-*`、`ios-187-device`）保留在发布分支，并移除 `contents: write`，改由所有者手动环境批准。
- **可替代方案**：保留分支但在仓库设置里禁用这些工作流（Actions 中可单独禁用）。
- **预期收益**：消除托管 runner 的意外执行路径，降低新 Agent 误用旧流程的风险。
- **实施成本**：低。
- **回归风险**：低，但删除分支前需要确认没有未合并的唯一提交。
- **验收标准**：远端只剩约 30 个有效分支；`actionlint` 检查通过；Actions 列表只显示当前工作流。
- **证据可信度**：高（API、远端 `git ls-tree`、历史运行数据）。

### CI-06　公开仓库上的自托管 Mac：当前控制到位，但残余风险高（P1，安全）

- **模块**：`.github/workflows/*.yml` 的触发与条件、仓库设置、`/root/.config/gh`（服务器登录）
- **证据状态**：已由仓库设置 API 和源码确认。残余风险为设计层面的判断。
- **已确认的控制（保留）**：
  - `fork-pr-contributor-approval` = `all_external_contributors`。
  - 所有 `pull_request` 工作流（`ios.yml`、`checks.yml`、`guides.yml`、`changelog.yml`、`ios-recheck.yml`）都要求 `head.repo.id == base` 且作者为所有者。
  - `pr-description.yml`（`pull_request_target`）不检出 PR 代码，只用 `gh api` 读取元数据，检查脚本从 main 读取（`pr-description.yml` 第 63 行）。
  - 仓库级 secret 为 0，仅有一个环境 `mac-light-setup`（限 main）。
  - `ios.yml` 的 `sign` 输入在公开仓库上会被拒绝（第 67–71 行）。
- **残余风险**：
  1. 任何具有写权限的账号（包括未来协作者）推送到 `feature/write-ios`、`release/ios-*`、`ci/*`、`qa/*` 等分支，都会让工作流在自托管 Mac 上运行分支中的代码（`push` 触发，见 `ios.yml` 第 3–5 行、`ios-merge-preview.yml` 第 6–8 行、`ios-recheck.yml` 第 7–12 行）。
  2. 旧分支中的工作流（CI-05）仍然可以在 push 时运行。
  3. `pull_request` 的条件依赖 `github.event.pull_request.user.login`，这是 PR 创建者，不是推送者。owner 之外的人在 owner 的 PR 上推送提交时，条件仍然成立。仓库目前只有一个写入者，所以这不构成当前风险，但策略依赖这一假设。
  4. `docs/macos-runner.md` 自己引用了 GitHub 的建议：公开仓库避免持久自托管 runner。
- **建议**：
  1. 为 `push` 触发的原生工作流增加 `github.actor == repository_owner` 条件（部分已有）。
  2. 清理旧分支（CI-05）。
  3. 只读 Mac 管理与提交账户分离（`docs/macos-runner.md` 已要求，需要确认是否执行）。
- **可替代方案**：把 Mac runner 改为私有仓库，或使用 GitHub-hosted 的 macOS 标签执行公开仓库的非敏感任务。公开仓库的托管 runner 是免费的，历史上就是这样用的。但这违反当前「只在 Mac 执行」的规则，需要所有者决定。
- **预期收益**：降低被误触发和被恶意分支利用的风险。
- **实施成本**：低。
- **回归风险**：低。
- **验收标准**：列出所有 `push` 触发的原生工作流并确认仅所有者可触发；`pr-description.yml` 的检查脚本来源仍为 main。
- **证据可信度**：配置和设置高；残余风险为判断。

### CI-07　合并闸门由服务器 systemd 定时器和 `MILES_AUTO_MERGE` 决定（P1）

- **模块**：`tools/ci/auto_merge.py`（服务器固定副本 `/opt/goodnotebility-auto-merge/7ccd044a…/tools/ci/auto_merge.py`）、`/etc/systemd/system/goodnotebility-auto-merge.{service,timer}`、仓库变量 `MILES_AUTO_MERGE`、ruleset `29877917`
- **证据状态**：已由 systemd 配置、journal 和仓库设置确认。自动合并的正确性已由源码和树比对确认（见 CI-02 和下文）。
- **现象**：
  - 定时器每 20 秒运行一次 `auto_merge.py`，`ExecCondition` 为 `wait-for-batch`。
  - 服务器固定副本与 main 的 `tools/ci/auto_merge.py` 当前内容一致（`diff -q` 无差异）。服务器使用 `/root/.config/gh` 的登录，其 scope 为 `repo, workflow, gist, read:org`。
  - main 没有分支保护（API 返回 404）；唯一 ruleset 要求「简体中文说明检查」。
  - journal（自 12-01 起）：自动合并 4 次。#417（静置约 2.5 小时后合并）、#419、#418、#435；每次合并后都核对了 merge commit 的 tree 和父提交。
  - #435（「【单独验证】画布助教只发送手动选中的一页 PDF」，涉及把 PDF 页发送给 AI）的检查证据完整：`verify-device`、`simulator`、`ui-peer` 均为成功，并非绕过门禁。
- **影响**：
  - 产品代码的合并不需要人工点击，只依赖：所有者的 `MILES_AUTO_MERGE=true`、CI 绿色、静置 5 分钟、批次通过。
  - 服务器上的副本不由仓库 CI 检查。若有人在 main 修改 `auto_merge.py` 但忘记重新安装，服务会运行旧代码，而仓库看起来仍然正确。
  - 服务器 token 的权限覆盖 main 写入。
- **反证（我考虑过的）**：服务的 fail-closed 行为良好：队列快照校验、基线变化检测、`STOP` 文件、合并后核对 tree。4 次 Traceback 都是 `artifact, =` 解包失败，没有产生误合并。
- **根本原因**：ruleset 只覆盖一个检查，合并策略主要靠自研协调器维持。
- **建议**：
  1. 为服务器副本增加哈希比对检查（CI 中比较 `/opt` 中的文件与 main 的同名文件，不一致时告警）。
  2. 用最小权限的细粒度 token 替换 `repo, workflow` 的经典 token。
  3. 为 main 增加正式分支保护（至少要求 `simulator`/`verify-device` 检查，以及所有者审批或明确的自动合并例外）。
  4. 把 `Traceback` 作为告警，而不是只留在 journal。
- **可替代方案**：使用 GitHub 原生 merge queue（当前 `merge_group` 仅在私有仓库启用，见 `ios-merge-preview.yml`）。
- **预期收益**：合并闸门可审计、可恢复。
- **实施成本**：中。
- **回归风险**：中（分支保护可能阻塞自动合并，需要同步调整）。
- **验收标准**：服务器副本与 main 的哈希一致性有自动检查；token 权限最小化；main 有显式保护规则。
- **证据可信度**：高。

### CI-08　CI 控制面过度复杂，选测逻辑多套并存（P2）

- **模块**：`tools/ci/`、`ios/ci/`、`.github/workflows/`
- **证据状态**：已由度量和源码确认（规模、重复）。
- **度量**：
  - 工作流文件 15 个（main），注册 31 个（含旧分支）。
  - CI Python 84 个文件、14,494 行，其中测试 6,966 行（约 48%）。
  - `MILES_*` 变量在 CI 代码中出现 40 个，在工作流中 26 个。
  - 文档 24 个，`docs/` 与 `AGENTS.md`、`ios/AGENTS.md`、`ios/README.md` 重复描述同一套规则。
- **重复的选测实现**（同一问题、不同代码）：
  1. `tools/ci/pr_scope.py:scope()`：决定 PR 启用哪些平台通道。
  2. `tools/ci/batch_rules.py:policy()`：决定是否进入拼批。
  3. `ios/ci/pr_tests.py:select()`：决定 XCTest 的范围。
  4. `tools/ci/auto_merge.py:coverage()`：决定自动合并前必须看到哪些检查。
  5. `ios/ci/pr_impact.py`、`ios/ci/shard_schedule.py`：分片和影响分析。

  每一套都依赖各自的路径列表（如 `SWIFT`、`RISK`、`MAINTENANCE`、`OPTIONAL`），彼此没有单一来源。例如 `batch_rules.RISK` 与 `pr_tests` 中的 `narrow` 判断没有共享定义。
- **影响**：新增一类文件时需要同步修改多处，漏改会导致一处放行、另一处拦截，或相反。
- **建议**：抽出一个「改动分类」模块（路径 → 风险类、原生驱动类、文档类），其余逻辑只消费其输出，并由单一测试覆盖。
- **可替代方案**：删除拼批（见 CI-09 的讨论），只保留「全量 + 冒烟」，把复杂度降到原来的约三分之一。需要权衡等待时间（见 3.3 节）。
- **预期收益**：可维护性和漏测风险都显著改善。
- **实施成本**：中到高（需要迁移现有测试）。
- **回归风险**：中。
- **验收标准**：所有选测决策都从同一分类函数得出；`test_pr_scope.py` 与 `test_auto_batch.py` 不再各自维护路径清单。
- **证据可信度**：高（度量）；收益为推断。

### CI-09　自动批量协调器本身不稳定（P2，实测）

- **模块**：`tools/ci/integration.py`、`tools/ci/batch_queue.py`、`tools/ci/auto_batch.py`
- **证据状态**：实测（40 次失败运行，抽样 8 份 `select` 日志）。
- **现象**：
  - 自动批量 40 次失败运行中，25 次失败在 `select`，14 次在 `publish`，8 次在 `native`（作业级，同一运行可能多项）。
  - 抽样 8 份 `select` 失败：`ValueError: main moved`（2 次，属于预期的 fail-safe）、`private repository only`（1 次）、`gh api … artifacts?name=ios-verdict-v1` 的 `CalledProcessError`（1 次）、Traceback 无法归因（4 次）、`Failed to CreateArtifact: Artifact storage quota has been hit`（1 次，整个失败集中仅 1 次）。
  - 其中一次 artifact 配额错误表明，协调器依赖 artifact 存储状态，而这是账号级资源。
- **影响**：协调器失败会取消一轮批次，并延迟后续 PR；部分失败需要人工看日志才能判断是否真的需要重跑。
- **建议**：把「状态」从 artifact 迁移到更稳定的存储（如仓库内的专用分支或 GitHub 的 commit status，二者都已部分使用）；对 `select` 的失败原因做分类统计，修复最常见的一类。
- **可替代方案**：减少拼批使用（见 CI-08），让大部分普通 PR 直接跑全量。
- **预期收益**：降低协调器失败率，减少重跑。
- **实施成本**：中。
- **回归风险**：中。
- **验收标准**：`select` 失败率明显下降，失败原因可在一个表里查到。
- **证据可信度**：实测（样本小，分类仍有大量未归因）。

### CI-10　失败与取消占用大量 runner 时间（P2，实测）

- **模块**：同 CI-03、CI-04
- **证据状态**：实测（3.48 天窗口）。
- **数据**：成功 65.2 小时（约 62%），失败 15.2 小时，取消 25.5 小时（失败加取消约 38%）。
- **影响**：每次失败都要整轮重跑，runner 时间被消耗。取消部分包括正常的同 PR 新提交替换，需要区分。
- **建议**：
  1. 修复 CI-04 中界面准备失败的根因，比重试更有效。
  2. 对同一 PR 的旧提交取消，保留（已有 `cancel-in-progress`），但统计真正的浪费（失败且未被后续提交覆盖的部分）。
- **可替代方案**：无。
- **预期收益**：（需要改进后实测）。
- **证据可信度**：实测（上限估计）。

### CI-11　一次性工作流和诊断工作流长期残留（P2）

- **模块**：远端分支上的 `ios-184-device-build.yml`、`ios-185-device.yml`、`ios-186-device.yml`、`ios-187-device.yml`、`stage-ios-184.yml`、`stage-ios-185.yml`、`pr119-exact-debug.yml`、`pr119-tap-diagnostic.yml`、`qa-fullsim-once.yml`、`ios-swift6-module-probe.yml`、`ios-widget-swift6-source.yml`、`mac-mini-readiness.yml`、`inspect-results.yml`
- **证据状态**：已由远端树和 API 确认。
- **现象**：这些工作流大多为一次性版本构建、诊断或探针。它们的运行数据（如 `Miles Write iOS` 66 次运行中 29 次失败）仍然出现在仓库的历史中。
- **建议**：把一次性工作流移到归档分支或删除，保留其结论到 `docs/` 中的一份记录。
- **证据可信度**：高。

### CI-12　文档与规则重复、变量过多（P3）

- **模块**：`AGENTS.md`、`CLAUDE.md`、`GEMINI.md`、`ios/AGENTS.md`、`docs/macos-runner.md`（215 行）、`docs/*ios*.md`
- **证据状态**：已由文件确认。
- **现象**：同一套 Mac 规则在根 `AGENTS.md`、`ios/AGENTS.md`、`ios/README.md`、`docs/macos-runner.md` 中重复描述，部分段落只是改写。`docs/macos-runner.md` 是一份 215 行的长文档，包含大量仅对历史排障有用的细节。
- **建议**：规则只保留一份权威来源（建议 `docs/macos-runner.md` 只写「怎么做」，`AGENTS.md` 只保留入口和红线），删除与代码重复的变量说明（可从代码生成）。
- **证据可信度**：高。

### CI-13　main 推送的原生验证依赖回执复用（P2，需复核）

- **模块**：`.github/workflows/ios.yml`（`plan` 路由，第 90–99 行）、`tools/ci/pr_scope.py`、`ios/ci/offline_gate.py`
- **证据状态**：源码确认；行为需要在真实 main 推送上验证。
- **现象**：`ios.yml` 的 `plan` 对 `push` 到 main 的路由步骤只运行检查，不设置 `simulator`/`device` 输出，因此 main 推送不再默认运行原生模拟器与设备作业。main 的正确性依赖：PR 批次回执（精确 tree 匹配）或 `ios-main-simulator.yml`（只在 `ci/test-main/*` 分支）。
- **影响**：若回执复用的 tree 比较存在缺口，main 上可能出现未经原生验证的树。
- **反证**：`docs/macos-runner.md` 描述的回执条件很严格（双亲、tree、工作流、尝试次数、回执有效期），且 `offline_gate.py` 中有对应检查。
- **建议**：对「直接推送到 main 且没有对应回执」的情况，增加一个显式的、可审计的 main 冒烟（可以是 `smoke` 而非全量）。
- **证据可信度**：源码确认；风险未复现。

---

## 4. 选测、批次、分片与回执复用的漏测审查

| 机制 | 结论 | 证据 |
|---|---|---|
| CI 快速通道（`maintenance_only`） | **可能漏测**，见 CI-01 | `pr_scope.py:76-94, 176-180`；`test_pr_scope.py:118-136` |
| 批次通过判定 | **可能误判通过**，见 CI-02 | `auto_batch.py:237-238`；`offline_gate.py:41-52, 184-185`；`integration.py:283-310` |
| 拆分路径（`parallel_gate`） | 较严格：`seen == cases` 且 `passed+skipped == len(cases)` | `parallel_gate.py:398-409` |
| `isolate()` 二分 | 逻辑保守：只返回实际一起通过的子集，不会合并两个半组的结果；组合失败且两半都通过时返回空集 | `auto_batch.py:16-41` |
| 批次 `attempt` 对非测试失败 | 非断言失败（如准备步骤）会抛异常中止整批，而不是拆分；安全但代价高 | `auto_batch.py:~200-215` |
| 回执复用（main 首次推送） | 严格（tree、双亲、工作流、尝试次数），未找到反例 | `docs/macos-runner.md` 复用章节；`offline_gate.py:155-186` |
| `test_pr_scope` 对合并快照的校验 | 要求 `commit == [sha, base, head]`，否则返回 None 并执行完整检查 | `pr_scope.py:changes()` |
| 自动合并 `coverage()` | 对 `ci` 通道改动不要求原生检查（见 CI-01） | `auto_merge.py:coverage` |

结论：**最具体的漏测路径是 CI-01**（已测试确认会跳过），其次是 CI-02（验证标准不一致）。拆分、回执复用和二分隔离的逻辑都比较保守，未发现会错误认定通过的路径。

---

## 5. 安全审查（公开仓库 + 自托管）

| 检查项 | 结果 | 证据 |
|---|---|---|
| fork PR 工作流审批 | `all_external_contributors`（良好） | `gh api …/fork-pr-contributor-approval` |
| 所有 `pull_request` 工作流的来源条件 | 均要求 `head.repo == base.repo` 且作者为所有者（良好） | `checks.yml:50-53`、`ios.yml:50-53`、`guides.yml:21-24`、`changelog.yml:38-42`、`ios-recheck.yml:40-45` |
| `pull_request_target` 工作流是否检出 PR 代码 | 否（良好） | `pr-description.yml:12-15, 48、63`、`checks` 只用 `gh api` |
| 仓库级 secret | 0 | `gh api …/actions/secrets` |
| 环境 | 仅 `mac-light-setup`，限 main | `gh api …/environments` |
| 默认 `GITHUB_TOKEN` 权限 | `read`（`default_workflow_permissions`），`can_approve_pull_request_reviews=false`（良好） | `gh api …/actions/permissions/workflow` |
| 未签名/签名导出限制 | 公开仓库禁止 Ad Hoc 签名（良好） | `ios.yml:67-71` |
| 自托管 runner 与公开仓库 | 高风险，见 CI-06 | 文档自身的警告 |
| 服务器自动合并 token | scope 含 `repo`、`workflow`，权限过大，见 CI-07 | `gh auth status`（已脱敏） |
| 合并门禁 | 仅一个 ruleset，见 CI-07 | `gh api …/rulesets/29877917` |

未发现 `${{ github.event.* }}` 直接插入 `run:` 脚本的注入点（我检查了 `pr-description.yml` 与 `ios-recheck.yml`，均通过环境变量传递）。本次没有系统性地检查所有 80+ 个 `run:` 块，这一点列为未覆盖。

---

## 6. 复杂度与可删清单（建议，需所有者确认）

| 对象 | 建议 | 理由 |
|---|---|---|
| 远端 432 个分支中的旧工作流登记（13 个文件） | 归档或删除 | CI-05、CI-11 |
| `stage-ios-184.yml`、`stage-ios-185.yml`、`ios-18x-device*.yml`（分支上） | 归档 | 一次性发布/构建；`contents: write` |
| `pr119-*.yml`、`qa-fullsim-once.yml`、`ios-swift6-*.yml`、`ios-widget-swift6-source.yml`、`mac-mini-readiness.yml` | 归档 | 一次性诊断 |
| 自动批次拼批（`batch_rules.py`、`batch_queue.py`、`integration.py`、`merge_batch.py`、`auto_batch.py`、`offline_gate.py` 的批次部分） | 评估是否可删，只保留「全量 + 冒烟」 | 代码量大、协调器失败率高（CI-09）；拼批节省的 Mac 时间需要实测，历史 `batch` 运行（33 次 native）规模不大。这是一项需要所有者决策的权衡，见 §7 |
| `MILES_*` 变量 40 个 | 精简到 5–8 个 | CI-08；多数只是为了历史兼容或过渡 |
| `docs/` 中的历史排障文档（`ios-*.md` 多份） | 合并进 `macos-runner.md` 或归档 | CI-12 |
| 服务器上的 `auto_merge.py` 副本 | 与 main 哈希比对，保留单一来源 | CI-07 |

---

## 7. 反对意见与权衡（对「删除拼批」的建议）

- **支持删除拼批的理由**：拼批协调器（约 3,000+ 行 Python 加上工作流）是 CI-08、CI-09 的主要来源；历史 `native` 批次只执行 33 次，规模小；普通 PR 直接跑全量的等待时间，如果 `simulator` 排队得到改善，可能并不比拼批慢很多。
- **反对删除的理由**：拼批对同时有多个小改动的时段确实省 Mac 时间；删除会让 `simulator` 排队的 P90 进一步变差（当前已经 86 分钟）。在没有测量之前，不能断定删除后净收益为正。
- **结论**：不应现在删除。应先修复 CI-01、CI-02、CI-09 的正确性问题，再用一周数据比较「拼批开启」与「关闭」下的 P50/P90 反馈时间，然后决定。

---

## 8. 目标流水线（建议，供讨论）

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
  │     ├─ 原生驱动改动或原生应用改动 → 编译 + 冒烟（八项核心）
  │     ├─ 普通应用改动 → 编译 + 关联套件（按分类表）
  │     └─ 高风险 / 发布 → 全量 + 未签名设备验证
  │
  ├─ 判定：期望集合 == 执行集合 且 failedTests == 0（同一函数，fail-closed）
  │
  └─ 合并：分支保护要求上述检查；自动合并服务只读取检查结果，不替代保护规则
```

与当前状态的差异：CI-01 的快速通道收窄；CI-02 统一判定；CI-07 把合并门禁放进 GitHub 的分支保护；拼批作为可选项，待数据决定。

---

## 9. 值得保留的设计

1. **同仓 + 所有者身份的多层条件**（`if` 中的 `head.repo.id`、`actor`、`triggering_actor`）。公开仓库的自托管 runner 能在这种前提下运行，说明作者理解风险。
2. **`pr-description.yml` 使用 `pull_request_target` 但不检出 PR 代码**，只读元数据，检查脚本从 main 取得（`pr-description.yml:48、63`）。这是正确的 `pull_request_target` 用法。
3. **auto_merge 的 fail-closed 设计**：快照一致性（`snapshot()` 检查 main 不变）、`potentialMergeCommit` 的双亲与 tree 校验、合并后核对 merge commit 的 tree 和父提交、`STOP` 文件。
4. **`publish()` 的幂等与基线检查**（`integration.py:283-310`）。
5. **`isolate()` 的保守二分**：只返回实际一起通过的组合，不拼接两个半组的结果（`auto_batch.py:16-41`）。
6. **回执的精确绑定**：tree、双亲、工作流路径、尝试次数、有效期均参与匹配（`offline_gate.py`）。
7. **`full-test-evidence.py` 的用例去重计数**：明确说明 suite 横幅、跳过用例和 bundle 名不算执行证据（`full-test-evidence.py:4-5`）。这是很好的测试原则。
8. **`test_pr_scope.py` 中对快速通道的反向断言**（列出不应进入快速通道的文件），这种写法便于回归。
9. **`docs/macos-runner.md` 对资源门槛、缓存隔离、签名限制的详细说明**，内容与代码基本一致。

---

## 10. 未覆盖范围

- 没有逐个审计 80+ 个 `run:` 块的注入风险，只抽查了 `pr-description.yml` 与 `ios-recheck.yml`。
- 没有检查 `tools/ci/mac-cache.sh`、`ios/ci/sign.sh`、`device-checks.sh` 的具体实现。
- 没有读取 `ios/ci/shard_schedule.py`、`ui_split.py`、`native_slot.py` 的完整逻辑，CI-03 的根因仍是推断。
- 没有获得步骤级耗时数据，界面 XCTest 实际重叠秒数未给出。
- 没有计算批次命中率和作废验证数量（artifact 保留期不足）。
- 没有读取 Mac 主机上的 `native-sample`/`web-sample` 日志（只读取了 GitHub 日志中的采样行）。
- 没有验证服务器 token 的实际权限范围（只读取了 `gh auth status` 中的 scope 列表，已脱敏）。
- 没有审计 `ios-merge-preview.yml` 的 `merge_group` 在私有仓库时的行为（当前仓库为公开，不适用）。
- 没有访问 Mac 主机，也没有读取钥匙串或账户状态（按规则禁止）。
- 没有触发、取消或重跑任何工作流（按任务要求）。

---

## 11. 复核清单

- [x] 所有指标都有样本量与时间窗口。
- [x] 「created_at 是否包含依赖等待」已验证（不包含）。
- [x] 「托管 runner 历史执行」已用日期分布确认。
- [x] 「自动合并是否绕过门禁」已核对 #435 的检查证据（未绕过）。
- [x] 「快速通道是否真的跳过 XCTest」已由源码和测试断言确认。
- [ ] CI-01 的真实漏测案例：未复现（需要所有者同意后，在隔离分支上验证）。
- [ ] CI-02 的错误通过：未复现。
- [ ] CI-03 根因：推断，需要准入日志。
- [ ] 批次命中率：无法精确测量。
