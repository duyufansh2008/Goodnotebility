# Goodnotebility 的 Mac 构建机

GitHub Actions 接收事件、调度、保存日志和必要产物。所有任务都在同一台 Apple Silicon Mac 上执行。两套运行器分别有独立的工作目录和临时目录。Xcode 构建与网页检查可同时进行。每个运行器一次接一个任务，不并发启动两组 Xcode 或两套模拟器测试。

| 运行器标签 | 负责范围 |
| --- | --- |
| `[self-hosted, macOS, ARM64, miles-ci]` | Xcode 27.3、设备、模拟器、合并验证、编译诊断、分片生产与执行、标签发布 |
| `[self-hosted, macOS, ARM64, miles-web]` | 网页、服务端、说明检查、分片授权、规划、资源核对与汇总 |

机器离线或某个运行器忙碌时，任务会等待。没有托管机回退。同一 PR 的新提交可以取消旧验证。网页任务内部将两个渲染器的类型检查分开并行，也会在打包时准备浏览器。预检中的一个任务槽仅指重型原生任务。

## 多代理调度

1. 各代理从最新 main 建立独立分支。涉及相同功能时先汇总，再由一个协调者推送并开同仓 PR。通过 `gh pr checks <编号>` 核对检查，通过 `gh run view <运行编号>` 核对事件、分支和任务。对照当前头提交和基础提交，以实际受测的合并快照为准。已排队或运行中的等价任务无需重复触发。
2. 标准 PR 自动验证，无须手动重跑。确实需要追加分组时，在目标分支执行 `gh workflow run checks.yml --ref <分支> -f extra_suite=canvas`。可选 `ink`、`canvas`、`documents`、`assistant`、`sync`、`search`、`render`、`ui`、`ci` 或 `all`。其中 `ci` 追加两组工程脚本测试，`all` 追加网页全组。
3. 单独核对原生版本时，`gh workflow run ios.yml --ref <分支>` 执行设备验证和完整离线 XCTest，默认不导出 IPA。运行前先核对目标分支已含专用 Mac 工作流。不要为并行开发批量触发全套验证。
4. 任务结束后向协调者返回提交号、运行链接、成功或失败的步骤、未测范围。不要把没有执行的任务算作通过。

## 运行条件

- 在仓库的 **Settings → Actions → Runners** 确认两套运行器在线，各有对应的四个标签。只允许仓库所有者触发普通任务，同仓 PR 还要核对来源。原生合并队列使用仓库的 `merge_group` 事件。说明检查从 main 单独读取脚本，标题和正文只作数据。
- 运行器会保留本机文件。工作流条件无法阻止拥有写权限的人更改工作流。只给受信任的人写权限。建议使用独立的非管理员 CI 账户，隔离个人钥匙串。开放仓库或允许不受信任的贡献者前，先移除这台运行器。参见 [GitHub 自托管安全说明](https://docs.github.com/en/actions/reference/security/secure-use#hardening-for-self-hosted-runners)。
- 当前统一使用 Apple Silicon、Xcode 27.3 (27C47)、模拟器 SDK 27.3 (24C60)、iOS 27.3 runtime (24C64)，保留一台名为 `iPad Pro 13-inch (M4)` 的模板设备。命令只用工作流的 `DEVELOPER_DIR`，不切换系统的 Xcode。
- 工具包括 Node.js 26、Homebrew 的 `gh`、`jq`、`cocoapods`、`python@3.13`、`icu4c`（提供 uconv）。网页任务校验并在本地准备 Bun 1.4.5。检出使用本次任务的令牌，禁用交互，不保存凭据。
- 工作目录、工具目录和临时目录必须位于 `/Volumes/CI-Storage`。开始重任务前，`tools/ci/mac-cache.sh` 检查挂载点、真实路径和空间。启动时要求系统卷至少空余 14 GiB，CI 卷至少空余 20 GiB。低于任一门槛时该卷最多等三分钟，每十秒复查一次。常规设备验证与模拟器运行时，每 10 秒复查一次。系统卷低于 10 GiB 或 CI 卷低于 8 GiB 时会停止本次 Xcode 命令。空间不足时停止启动任务，不清理其他数据。iOS 任务还用 `tools/ci/mac_host_preflight.py` 核对工具链、CPU 和内存。
- 主工程从本地 `NoteOCR` 包链接同一份 iOS 静态推理库。版本及校验值见[依赖来源](../ios/NoteOCR/Vendor/sherpa-onnx/README.md)。避免解析上游多平台清单里带无效资源链接的 macOS 包。
- macOS 上 Playwright WebKit 26.6 在重载并销毁后台 GPU 设备时崩溃。仅该 CI 浏览器使用画板已有的主线程 GPU 回退，仍执行重载、离线和笔迹断言。该结果不覆盖 WebKit 的后台 GPU 路径。Chromium 和产品运行时不变。

## 复用范围

`$RUNNER_TOOL_CACHE/Goodnotebility/v1/` 下的 `main` 用于主分支和发布标签，`review` 用于其他分支及 PR。检出仍清理工作区。缓存目录彼此分开，无法提供不同系统账户之间的安全隔离。

| 工作 | 可以复用 | 每次重新执行 |
| --- | --- | --- |
| Web 和服务端 | 用 package.json、bun.lock、Node 和 Bun 版本核对依赖，命中后在 APFS 上克隆副本。另存浏览器和经过校验的 OCR、语音模型 | 类型检查、构建、兼容性及浏览器测试 |
| iPad | 按 Xcode 构建版本分开的 SwiftPM 下载和模拟器 DerivedData | 创建临时 iPad、运行选定用例、核对本次结果，在退出时删除本次设备 |
| 设备编译 | 普通验证保留独立的设备 DerivedData 和 CocoaPods 工程。工程、打包脚本、Podfile、锁文件或 pod 版本变化会重建该工程 | 同步最新源码，编译并检查本次应用和组件 |
| 手动分片、诊断、IPA | 可以使用依赖下载缓存 | 诊断、分片生产和 IPA 仍用新构建目录。分片间仅传同次运行的受检产物。签名仍限手动 main 请求 |

普通作业在启动时记录尚不存在的输出目录，上传所需证据后，即使检查失败也只回收本次新建的临时编译产物、网页依赖副本、模型副本和打包目录。不会跟随符号链接或删除原有目录。运行器负责回收临时工作区。

首次构建、依赖或工具链变化都可能触发重新下载或编译。常规验证限制 Xcode 同时执行五个构建操作。上次构建成功、工程和依赖定义未变且 SwiftPM 的解析状态仍在时，跳过远端更新检查。Xcode 决定哪些目标可以增量构建。测试结果沿用原先的验证规则，只有标签任务能按同提交、同次运行的完整主分支记录复用 XCTest 证明。

## 核验和维护

在 Actions 打开一个任务，检查运行器标签，以及日志中是否有 `Reusing locked Web dependencies`、`Reusing CocoaPods workspace`、`Reusing device DerivedData` 或 `Reusing simulator DerivedData`。这些消息表示找到了上次的输入，实际编译量应结合 Xcode 日志检查。比较相同提交时，将排队、准备依赖、编译和执行用例的耗时分开。

以下检查在专用 Mac 上的仓库根目录执行。

```sh
python3 -B -m unittest discover -s tools/ci -p 'test_*.py'
python3 -B -m unittest discover -s ios/ci -p 'test_*.py'
```

变更工具链时同步更新工作流、预检、模拟器型号和分片试点的版本检查。出现缓存异常时，先停止投递并等待当前任务结束，再把受影响的本项目缓存目录改名保留，下一次会冷启动。若要回退调度规则，回退迁移 PR。旧任务重跑仍使用原始工作流，旧分支需要同步 main 才能采用这里的配置。
