# 私有 macOS 测试机：接入前检查

**当前未启用此通道。** 本页不改变任何工作流、分支保护、合并门禁或发布行为。公开仓库现有 iOS CI 继续使用原来的 `xcode-27` 标签；标签本身不能证明机器是 GitHub 托管还是自托管，也不能限制谁可以把任务送给它。不要给新机器添加这个标签并注册到本公开仓库。能用 GitHub 托管机满足工具链时优先使用托管机。

## 谁可以给机器发任务

GitHub [不建议在公开仓库使用自托管运行器](https://docs.github.com/en/actions/reference/security/secure-use#hardening-for-self-hosted-runners)：运行器可能保留前一项工作的状态。只改 `runs-on`、排除 fork 或使用一次性注册，都不能证明主机安全。

若维护者日后**另外批准**试点，使用独立私有调度仓库、受限写权限、受审查的受保护默认分支和一次一台的干净 macOS VM；公开仓库不能访问该运行器。私有调度端只接受获准维护者主动请求，验证要测的完整 SHA 正是受信任上游 main 经审查的版本；不接受 PR、fork、任意分支/脚本或其他工作流上传的产物。固定依赖与第三方 Actions；使用只读权限及无持久凭据的 checkout。不接入个人 Mac、登录账户/钥匙串、签名密钥、内网资源、特权套接字或上一任务的可写缓存。无法保证上述隔离就不启用，不把等待此机器加入现有门禁。

## 工具链与容量

先从**已知可信的基线机器**记录版本；不能在候选机上读取后原样填回。切换仅作用于当前命令环境，不调用全局 `xcode-select`：

```sh
export DEVELOPER_DIR=/Applications/Xcode_27.1.app/Contents/Developer
/usr/bin/xcodebuild -version
/usr/bin/xcrun --sdk iphonesimulator --show-sdk-version
/usr/bin/xcrun --sdk iphonesimulator --show-sdk-build-version
```

保存三项值（Xcode build ID、SDK 版本、SDK build ID）。在候选 VM 上，以将来运行任务的非管理员账号执行以下检查，参数替换为可信记录与已存在的工作目录：

```sh
python3 tools/ci/mac_host_preflight.py \
  --xcode-build "$BASELINE_XCODE_BUILD" --sdk-version "$BASELINE_SIM_SDK" \
  --sdk-build "$BASELINE_SIM_SDK_BUILD" --work-volume "$JOB_WORKSPACE" --host-job-slots 1
```

预检要求原生 arm64 macOS、固定路径 Xcode 27.1、与基线完全一致的模拟器 SDK、至少 4 个物理核心、16 GiB RAM、工作卷至少 64 GiB 可用。这些是**本试点的初始预算，不是 Apple 最低要求或性能保证**；工作目录、DerivedData 与产物都放在所检查的卷上。每台物理 Mac 同时只允许一个任务（包括它的所有 VM）；参数只是核对规划，**不是锁**，私有调度器仍须统一限制。需要更多并行度时优先加独立主机，不能把分片数直接当成单机承载能力。

返回 0 仅表示上述条件满足；非零则保留现有路径。预检不注册机器、不拉代码、不编译、不启动模拟器。它不证明安装了指定 iPad runtime、业务测试通过或隔离生效。将来第一次验证要单独核对 runtime/设备类型、依赖安装和 VM 销毁策略，再用获准的同一 main SHA 对比现有通道的发现/通过用例数、排队与运行时间；证据相符前不作为必需检查，不用于签名或发布。

夹具可在 Linux 或 macOS 离线运行：`python3 -B tools/ci/test_mac_host_preflight.py`。所有系统/工具链信息均为模拟值，不代表实测 Mac。

## 结束或回退

停止私有调度；取消尚未开始的试点任务，等待活动任务安全结束。销毁每个用过的 VM、工作目录、模拟器数据、DerivedData 和本地缓存，检查 GitHub 侧的临时运行器登记已失效，并按既定期限删除私有试验产物。保留脱敏的核验摘要；不把异常产物提升为正式测试证据。原有公共仓库流程不需要改动。参见 [GitHub 一次性运行器与日志](https://docs.github.com/en/actions/reference/runners/self-hosted-runners#ephemeral-runners-for-autoscaling) 和 [Apple 命令行工具设置](https://developer.apple.com/documentation/xcode/configuring-command-line-tools-settings)。
