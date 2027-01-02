# 按改动选择测试

依赖安装、编译、测试与浏览器操作由[专用 Mac 工作流](macos-runner.md)执行。[开发环境](development.md)说明依赖。下表列出仓库根目录下的检查入口，`.mjs` 用 Node，`.ts` 用 Bun。浏览器测试从 `dist/` 读取构建结果，先运行 `bun run build`。清除用于线上验证的 `WRITE_URL` 和 `WRITE_PUBLIC_URL`，使用本机隔离服务。

| 改动 | 从这里开始 | 需要加测的边界 |
| --- | --- | --- |
| 首页、试写 | `node tests/ui/board-home.mjs` | 公开页面、未登录、窄屏、首帧、离线重开 |
| 笔迹与套索 | `node tests/ink/ink-stability.mjs`、`node tests/ink/lasso-erasure.mjs` | 预览、抬笔、擦除、撤销与跨端样例 |
| 文档与存档 | `bun tests/documents/segmented-backup.ts`、`node tests/documents/local-files.mjs` | 离线包就绪、批注、旧版本、清除浏览器数据后恢复 |
| 渲染 | `node tests/render/renderers.mjs`、`node tests/render/render-performance.mjs` | 设备丢失、旧渲染模式、统计与省电模式 |
| 云端 | `node tests/server/ios-google.mjs`、`node tests/sync/drive-sync.mjs`、`node tests/sync/notability.mjs` | 会话隔离、拒绝授权、重试及冲突 |
| 助教 | `node tests/assistant/ipad-tutor.mjs`、`node tests/assistant/assistant-objects.mjs` | 权限、上下文上限、编辑与撤销 |
| 搜索 | `node tests/search/search-models.mjs`、`node tests/search/local-search.mjs` | 未开启时无模型下载、断网重开和定位 |

`bun run test` 运行基础浏览器回归。测试必须使用独立上下文与假数据。Service Worker 已接管页面不代表文档资源已缓存。对只在 WebKit 失败的测试，先确认 Playwright 浏览器版本与系统库匹配。可用 `WRITE_WEBKIT` 指定可执行文件。

原生修改在 macOS 上使用 [XCTest](../ios/README.md#验证)。跨平台工作先核对[生成文件](compatibility.md)。报告运行环境及可观测的行为，分别列出未验证的真实硬件、授权或线上链路。

## 原生测试证据和调试入口

客户端行为统计以实际执行并断言结果的 XCTest 为准，跳过和未执行另列。Python 类名中的 `SourceContract` 检查源码、配置或文档结构，`ReferenceModel` 检查参考模型，`Behavior` 调用脚本自身的逻辑。三者都不计入客户端行为覆盖。保留配置约束的失败门槛。示例见[分页打开用例对照](../ios/PAGED-OPENING.md#验证与限制)。

下表记录主应用内测试和实验所需的条件编译入口。工程的标准 Release 配置未定义 Swift 的 `DEBUG`，这些入口按源码条件不启用。此结论未核对发布二进制。

| 范围 | 入口和用途 |
| --- | --- |
| Debug | `BoardStore.beforeWrite` 在日志或检查点发布前模拟磁盘故障，`Library.beforeIndexWrite` 在书架索引替换前验证失败回滚。均仅作用于单个实例 |
| Debug | `NotebookChunkLab` 实验开关和 `DeskLifecycle` 的影子检查点用于对照存档版本。实验结果另记 |
| Debug 模拟器 | `SimulatorLaunch`、`MilesWriteApp` 准备临时书架，隔离最后一本删除、开本与 PDF 导出用例。`WritingDesk`、`DeskLifecycle`、`PagedOpening.Loader` 协调切本后的迟到结果 |
| Debug 模拟器 | `BoardStore`、`BoardArchive`、`Recording.Clip` 只在指定音频摘要验证后触发回调，用于复现解码中的停顿和文件替换 |
| Debug 模拟器 | `NotePages` 和 `DeskPDFExport` 在第一页完成时暂停，给取消和清理提供可重复的测试时机 |
| Debug 模拟器 | `SettingsTutorial` 重置初次引导偏好，`AssistantPanel` 准备合成公式表格，复现第一次使用和公式编辑 |
| Debug 模拟器 | `DeskControls`、`DeskTable` 提供笔记和表格标识，`DeskToolbar`、`GraphTutor` 提供公式和样条点数量，便于 UI 测试核对实际对象 |

## 拉取请求的测试影响范围

先按[实际差异](macos-runner.md#pr-按改动选测)确认是否需要启动模拟器。已核实的词表和 Xcode 工程整理只跑对应的静态、资源或设备检查。检查结果见 `plan`，计划内跳过不再补跑。

普通同仓 iPad PR 能核实合并提交的双亲、影响落在已登记的单一领域时，可在八项核心测试上追加测试组。跨领域文件、未登记源码、共享配置、改名、删除或改到不相关的测试都回退到完整离线套件。新增 Swift 文件仅在已登记测试类的同名目录、类声明和目标成员均吻合时允许选测。改动触及整个 `SearchTests` 时也回退，避免整组包含与联网 OCR 的单项排除相互冲突。完整离线套件只排除联网 OCR。

只修改多个已登记的 UI 测试文件、`HomeTests` 或 [公共辅助方法](../ios/MilesWriteUITests/Support/UITestSupport.swift) 时，运行八项核心测试和全部 UI 用例。修改独立的更新日志画板时覆盖日志、设置、设置导航和原生服务。主分支和合并候选仍执行完整离线回归。

测试标识由目标、类和方法组成。首次从单文件拆到同名目录时，原生计划在合并快照中对照 PR 基线，逐类检查原有标识和断言行。专用 Mac 的 `python3 -B ios/ci/check-test-plans.py --sources` 输出当前标识到文件的 JSON，包括单独启用的 OCR。分组、故障注入及专项入口见 [单元和集成测试](../ios/MilesWriteTests/AGENTS.md) 与 [界面流程](../ios/MilesWriteUITests/AGENTS.md)。

遇到还在修改旧测试文件的同仓分支时，先用 `git merge-tree --write-tree --name-only origin/main HEAD` 预览冲突。用 `git diff origin/main...HEAD -- ios/MilesWriteTests ios/MilesWriteUITests` 确认分支实际修改，按类和方法名在主线定位现文件。把原方法的改动带到对应扩展，新增方法放入同主题文件。保留条件编译、`@MainActor`、夹具生命周期和断言，避免整份恢复旧文件。即使 Git 自动合并，也要核对新增用例在合并树中仅出现一次，确认辅助方法在新位置可见，并检查正式回归中的对应标识。

`ios/ci/pr_impact.py` 登记额外依赖的证据。例如修改 `InkModel.swift`，除原笔迹测试外，还会选中直接使用 `InkModel` 的文档和云端测试。维护规则时应核对真实用例，运行 `python3 -B ios/ci/test_pr_tests.py`。静态类型引用不是完整调用图，不证明历史故障覆盖率，也不改变主分支全量测试或发布门禁。

编辑器的布局与工具栏改动覆盖画板、文档、笔迹、设置、互通、助教、会话与全部界面用例。助教、文档、同步的映射分别纳入会话取消、导出生命周期和云端回执测试。编辑窗口身份、原生输入、恢复、写入、文档分享与授权等入口仍需完整验证。新文件先核对所属目标和依赖，再给选测登记准确文件名与跨域用例。没有证据时沿用完整回归。

选测还会读取同一合并提交中的 Xcode 工程。目录名相似不代表同属一个编译目标：改动的 Swift 源码和选中的测试组都必须是对应目标唯一拥有的源码。应用和两个测试目标按受审的 Xcode 同步根目录、例外集合及本次 Git 树展开，Widget 保留显式引用。归属不明、工程引入未审查的自动目录或条件配置、系统属性列表解析不可用时，改跑完整离线套件。未签名设备验证还检查编译后的字符串表、静态资源和说明文件隔离。图谱只核对本工程现有的 App、Widget、单元及 UI 测试目标归属，不证明 Swift 编译输入闭包。Widget、NoteOCR、外部 SDK、资源及生成文件仍不走选测；没有跳过任何编译工作。

## 按领域选跑原生 XCTest

在 Xcode 切到共享的 **MilesWriteFocused** scheme，在 Product → Test Plan 选择计划后运行。它是开发时的快捷入口，不是发布门禁；默认的 **MilesWrite** scheme 和 `ios/ci/test.sh full` 仍覆盖单元和 UI 两个目标。不要把单个计划通过当作整套通过。

| 计划 | 主要覆盖 | XCTest 工作进程 |
| --- | --- | --- |
| CoreTests | 已逐个检查的笔迹几何、采样和助教函数图形计算；只用内存中的输入 | 可并行 |
| InkTests | PencilKit、笔迹兼容、原生路径与渲染 | 串行 |
| StorageTests | 存档、云备份、日志、镜像、重放与同步 | 串行 |
| AssistantTests | 助教工具、来源、练习与录音处理 | 串行 |
| UITests | 整个 UI 测试目标，包括首页、设置及书写 | 串行 |
| IntegrationTests | 其余离线用例，包括文档、检索、原生服务、互操作及尚未归类的新测试 | 串行 |

例如在配好依赖的 Mac 上，进入 `ios/`，设置 `UDID` 为可用 iPad 模拟器的 ID，再运行：

```sh
xcodebuild test -project MilesWrite.xcodeproj -scheme MilesWriteFocused \
  -testPlan CoreTests -destination "platform=iOS Simulator,id=$UDID" \
  -maximum-parallel-testing-workers 2
```

其他计划换成对应名称，移除工作进程上限；不要强制开启并行，或让多条命令同时占用同一台模拟器。画板目录、账户/偏好、模型缓存、文件和 UI 状态可能共享，不因名字带“单元测试”就自动并行。联网模型下载仍只用 `ios/ci/test.sh ocr`，不在这六组内。

新增用例默认走串行。只有明确审查过输入、间接依赖、测试类的 setup/teardown 及共享状态后，才能把**单个方法**放入 Core。调整其他组的选择器时，同时更新 Integration 的排除项；运行 `python3 ios/ci/check-test-plans.py` 可在不启动 Xcode 的情况下检查六组不漏、不重、没有误收联网 OCR。耗时变化应通过同机同提交的多次运行测量，不能从分组直接推算。

## 可选的原生性能专项

先核对同提交是否已有 `iPad recheck performance`。所有者可在同仓分支用 `gh workflow run ios-recheck.yml --ref main -f suite=performance` 调度，把 `main` 换为待测分支。专项沿用完整的方法核对，耗时没有通过门槛，也不替代合并验证。下载该次尝试的 `iPad-performance-*` 产物，按 `performance.json` 的提交号、模拟器和 Debug 配置对齐原始样本。重复测量应记录各场景次数、范围和同机并行负载。

- `launch` 从进程重启算到书架可点，沿用测试中已有的应用数据。`resume` 从后台回前台。`shelf` 从 120 本书架首屏滑到指定的近末尾笔记，`switch` 从点击该笔记到核对画板归属和笔迹数。时间包含 XCTest 同步。
- `raster` 记录同页两次请求及对象复用。`pan` 在 120 页合成 PDF 上平移一分钟并变换缩放，`frames` 保留主线程回调间隔与目标周期。超过目标周期 1.5 倍计入 `overruns`。该读数不能证明物理掉帧或触笔延迟。
- `search` 依次记录首次查询与复用。`vision` 只用系统识别合成图像，`available=0` 表示未拿到结果。`audioInk` 在合成 AAC 编码时追加笔迹，不启用麦克风。CPU 时间覆盖进程，内存取区间结束时的占用。真实录音、功耗、热稳定性和 Release 表现须另行验证。

## 分组运行

从仓库根目录执行。先用 `bun run test:all --list` 看清单。每个测试在独立进程中顺序运行，失败后继续收集其余结果，最后返回非零状态。聚合命令拒绝线上 URL，单文件的显式环境选项仍可使用。

| 命令 | 覆盖范围 |
| --- | --- |
| `bun run check:shared` | SVG、日志、助教工具定义与原生笔迹样例，无需 Xcode |
| `bun run test:smoke` | 基本书写、导出、撤销、离线重开。Mac 网页检查还在各引擎中用新上下文、独立本机服务运行首页。设置 `MILES_SEPARATE_WEB_BROWSERS=true` 恢复分开启动 |
| `bun run test:ink` | 手写、触摸、预测、套索和擦除 |
| `bun run test:canvas` | 画板、手势导航、文字、公式和对象变换 |
| `bun run test:documents` | 离线包、文档、媒体、备份，媒体样例需要带 libvpx 的 FFmpeg |
| `bun run test:assistant` | 助教、图表、文件引用和工具协议 |
| `bun run test:sync` | Drive 和共享日志 |
| `bun run test:search` | 本机识别与模型下载，另可用 `WK=1 node tests/search/local-search.mjs` 验证 WebKit |
| `bun run test:server` | 会话、授权、日志和服务端助教，无需浏览器 |
| `bun run test:ui` | 首页、设置、教程、语言与菜单 |
| `bun run test:render` | 兼容渲染、GPU 与帧统计，部分测试需要可用的 Vulkan 或 SwiftShader |
| `bun run test:all` | 上述全部网页与服务端测试组，按各脚本默认引擎运行，不包含 XCTest |

新测试放入相应的 `tests/<分组>/`，支持独立执行的 .mjs 或 .ts。复用的测试服务与断言放在 `tests/fixtures/`。[专用 Mac](macos-runner.md) 在同仓 PR 和 main 上分别运行当前和原版的类型检查、共享资源、双构建、服务端回归、文件兼容和浏览器冒烟测试。按改动补跑对应的完整分组。

同仓 PR 按[改动选测](macos-runner.md#pr-按改动选测)。需要设备验证时，Xcode 会编译设备版并检查未签名的应用包。iPad 模拟器的选测和全量回退规则见[拉取请求的测试影响范围](#拉取请求的测试影响范围)，不会访问真实 OCR 模型 CDN；不做整套 UI 预览、不上传 IPA、不签名或发布。main、标签及正式预览的验证策略见 [iOS 指南](../ios/README.md#验证)。来自 fork 的 PR 不使用专用 Xcode 运行器。

原生测试删并依据见 [iOS 测试取舍](ios-test-audit.md)。三种真正需要联网的 OCR 模型用例集中为单独命令 `ios/ci/test.sh ocr`；修改 OCR 模型、来源或识别实现时跑这一组，不能用未运行的离线检查替代。

### iPad 文件与多窗口交接

在没有个人资料的测试设备使用临时笔记。自动检查分别覆盖文件面板、真实 PDF 与可编辑备份往返、分页事务和只读逐页解析。以下系统交接仍需在支持多窗口的 iPad 上确认。

1. 在两页纸上各写一笔。确认文件面板说明 PDF 用于交作业、可编辑备份用于恢复。分享整本 PDF 到「我的 iPad」，先取消一次再保存。确认原笔记仍有两笔，导出的 PDF 有两页。
2. 在另一本已有一笔的笔记中选择该 PDF，先取消再按页插入。确认只增加两页，撤销、重做、退出再打开后仍能定位这两页，原 PDF 仍可读取。插入中遇到手写结算时，等落笔结束再重试，同一份讲义应只插入一次。
3. 保存可编辑备份，在更多操作中恢复为副本。只在副本中加一笔，重新打开后副本有三笔，原件仍有两笔。
4. 在两页分别键入不同文字，保存后从书架打开只读对照。初始为快照，点「阅读本页文字」只显示当前页文字。翻到下一页应替换文字，切回快照后不可编辑。关闭对照，重启后用同一本笔记复查。
5. 连接实体键盘，点纸输入文字。按 ⌘Z 和 ⇧⌘Z 时应只撤销和重做输入，焦点留在文字框中。切回画笔后再撤销应整体移除本次输入。
