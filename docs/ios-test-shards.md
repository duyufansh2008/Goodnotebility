# iPad XCTest 分片协议（v1）

这是隔离运行的选择器和核验器，不会自行排队、启动模拟器、编译或发版。默认 XCTest、合并候选和发版证据依然按原入口执行。只想在 Xcode 中运行一个领域时，使用[已有原生测试计划](testing.md#按领域选跑原生-xctest)。

- `python3 ios/ci/test_shards.py plan --mode full > plan.json`：在真实 checkout 生成稳定矩阵，最多六行。直接从六份原生计划读取选择器：Core、Ink、Storage、Assistant、UI、Integration。PDF／文档、无明确归属的新用例仍由 Integration 接手；不为控制器或 UI 方法建立跨域重复组。完整 UI 目标、Integration 的剩余单元目标采用 Xcode 自身的发现机制，不是把今天的用例数写死。联网 Paddle OCR 仍须显式单独执行。
- `--mode changed`：在可信的 PR 合并树上由原有 `pr_tests.from_merge` 核验两位父提交，选择完整模块组加共用的核心冒烟方法；仅在每个组可验证时缩小范围，其他情况回退到 full。未知原生计划结构拒绝生成矩阵，不把它当成“零个测试”。
- 每行独占模拟器 UDID、工作目录、临时目录与结果包。不得复用其他任务正在使用的模拟器或共享可写工作区。一次串行执行一行，`-parallel-testing-enabled NO`，不重试；界面、账户、持久化、模型及文件的测试均不在一个设备上并发。保留原有 Xcode Core 计划的并发能力作为独立入口。构建产物与 checkout 必须为相同 SHA；调用者按数组逐个传递行中的 `only` 和 `skip` 参数，不求值字符串。
- 只有测试进程真实以 0 退出后，用同一个 `.xcresult` 运行 `xcrun xcresulttool get test-results summary --path <result.xcresult>` 和 `xcrun xcresulttool get test-results tests --path <result.xcresult>`，分别得到 `summary.json` 和 `tests.json`。执行 `python3 ios/ci/test_shards.py receipt --plan plan.json --shard core --tests tests.json --summary summary.json > receipts/core.json`（其他分片类推）。忽略任何失败、取消或跳过的作业会破坏协议。收据不含截图、日志、用例名称或个人内容。
- 最后一岗先确认所有矩阵作业成功，再执行 `python3 ios/ci/test_shards.py verify --plan plan.json --receipts receipts`。目录必须是本次运行对应的平面收据集，不能混入旧尝试、新增、缺失或复制的分片；若需要重跑，请重跑整组。摘要必须零失败、零跳过，且预期测试的结构化身份必须逐个通过，各出现一次。终端日志只供诊断，日志与 UIKit 警告混杂不能影响判定；缺失结果或未知结果结构须失败，不能改用日志或宽松计数放行。这里只核验本次范围，changed 通过不等于全量通过。

**时间与资源如何比较：**使用同一提交、同套设备和相同离线范围；单独记录等待运行器、一次编译、产物压缩和传输、模拟器启动、各分片执行和汇总的耗时。墙钟时间看最长并行路径，资源开销看各运行器实际占用时长之和；不要拿用例数当时长，或假设六个槽位始终可用。建议对照三次以上冷/热运行，报告中位数和最慢分片，再考虑按实测拆分 Integration。未运行 Apple 流程前没有可报告的加速比例。

离线检查（不运行 XCTest）：`python3 ios/ci/check-test-plans.py`、`python3 ios/ci/test_shard_contract.py`。
