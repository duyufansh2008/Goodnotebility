# 原生单元、组件与集成测试

仅修改本说明时，先查[选测摘要](../../docs/macos-runner.md#pr-按改动选测)和开发文档检查。Mac 会核对 Xcode 已将本文件排除在测试目标之外。同步修改测试源码或测试计划时，仍须核对所选 XCTest 的实际结果。

测试 Target 通过 `@testable import MilesWrite` 访问应用。根目录的 `<类名>.swift` 定义唯一的 `final class <类名>: XCTestCase` 并持有每例夹具。新增独立主题时在同名目录写 `extension <类名>`，以 `func test功能条件和结果()` 声明无参数方法，可用 `@MainActor`、`async` 和 `throws`。目录只分一层，同一 Target 的 Swift 文件名须唯一。

| 改动位置 | 应核对的输入和结果 |
| --- | --- |
| [BoardTests](BoardTests/) | 以 [临时 store](BoardTests.swift) 创建样本。保存与恢复见 `BoardAutosave`、`CheckpointRecovery` 和 `ChunkHistory`，核对故障注入后原件、检查点和下次打开。书架和分页开板各有独立文件。录音与识别见 `RecordingCapture`，离开笔记及题卡回听见 `RecordingNavigation` |
| [PencilTests](PencilTests/) | [原生画布回归和夹具](PencilTests.swift) 保留预留页、视口和原色笔迹的联动场景。新增分页编辑、套索、笔迹和撤销用例分别放在 `PagedDrawing`、`LassoTransactions`、`NativeDrawing` 和 `UndoAndControls` |
| [DocsTests](DocsTests/) 与 [InteropTests](InteropTests/) | 分别检查导入和阅读器边界、跨端笔记与录音打开。工具栏导入、分页插入与重试共用 `PageInsertion` 中的 PDF 夹具。保留格式、权限、损坏数据和容量边界用例 |
| [CloudTests](CloudTests/) 与 [NativeServicesTests](NativeServicesTests/) | 用 [Support](Support/) 中的模拟传输和请求记录检查并发及外发限制。按用例重置状态，禁止发送真实笔记或凭据。系统搜索的授权与旧索引清理见 `SpotlightPrivacy` |
| [SearchTests](SearchTests/) 与 [SettingsTests](SettingsTests/) | 核对索引和账户隔离、模型许可及系统入口。`HandwritingControl` 用独立临时索引和仅 Debug 模拟器可用的 `installTestReader` 核对自动识别准入。真实 OCR 用例继续单独显式启用 |
| [AssistantTests](AssistantTests/) 与 [TutorPracticeTests](TutorPracticeTests/) | 用合成输入核对流式输出、提供方权限、题目收录和复习草稿 |

局部辅助方法随用例放置，跨主题夹具才放在类入口，跨类工具放在 `Support/`，其中不写测试方法。每例负责清理自己的文件、故障钩子、偏好和任务，依赖 UIKit 的操作保留主线程隔离。新套件默认进入 Integration，只有逐方法审查过的纯逻辑用例进入 Core。

迁移前的 `MilesWriteTests/<类名>.swift` 对应迁移后的同名入口及目录。类和方法决定稳定标识，移动文件无须改标识。首次将一个类从单文件拆到同名目录时，原生 PR 的计划步骤会对照基线的用例标识和断言行，输出移动数量。先完成原样迁移，再修改断言。

专用 Mac 的 `python3 -B ios/ci/check-test-plans.py --sources` 会核对分区并输出标识到文件的 JSON。若改名，须同步 [测试计划](../TestPlans/)、[专项](../ci/recheck.py)、[冒烟清单](../ci/smoke-tests.txt) 和 [选测映射](../ci/pr_tests.py)，核对正式回归的逐例结果。执行规则见 [测试指南](../../docs/testing.md)。
