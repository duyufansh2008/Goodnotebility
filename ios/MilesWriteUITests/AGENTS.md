# 原生界面流程

界面测试独立启动应用，仅通过启动配置、可访问性元素和系统交互验证结果。测试拥有本轮生成的 UUID、样本和截图。应用侧模拟器准备保留 `#if DEBUG && targetEnvironment(simulator)`，不得读取用户资料或依赖其他用例留下的笔记。

| 类与专项 | 新增或查找流程 |
| --- | --- |
| [HomeTests](HomeTests.swift) · `home` | [书架、恢复与题卡](HomeTests/) |
| [WritingTests](WritingTests.swift) · `writing` | [文档导出、图形公式与内嵌表格](WritingTests/) |
| [SettingsNavigationTests](SettingsNavigationTests.swift) · `settings` | [教程、日记、助教及历史导航](SettingsNavigationTests/) |
| [TutorRevealDraftTests](TutorRevealDraftTests.swift) · `tutor-ui` | 收起助教后继续书写，再展开核对未发送草稿。设置专项不包含该类。 |

原根文件保留类入口和基础流程。新增主题在同名目录写 `extension WritingTests` 等对应扩展，文件名在此 Target 内唯一。保留 `MilesWriteUITests/类名/test方法名`，专项、优先顺序、分片耗时和回执都使用这个标识。查看专用 Mac 的 `python3 -B ios/ci/check-test-plans.py --sources` 输出可反查现文件。

- [公共等待及附件](Support/UITestSupport.swift) 只封装跨类操作。分别确认出现、可点、可用、消失及手势完成。不要靠固定休眠、放宽断言或跳过失败稳定流程。
- [优先顺序](../ci/ui_priority.py) 只能重排已选用例。纸面输入保留既有书架准备和 [分片限制](../ci/ui_split.py)。若改共用等待逻辑，覆盖所有界面类。
- [复习卡](HomeTests/QuestionReview.swift) 要等真实键位就绪，最后一笔之后直接关闭。[配置模型](SettingsNavigationTests/TutorNavigation.swift) 先收起键盘，再触发表单重排。已展示且主动关闭的控件可先检查消失，手势结束、系统弹窗和否定断言保留单独同步。按[实际耗时](../../docs/engineering-health.md)比较相同方法及冷启动次数。
- 仅修改本说明时，核对原生计划中的工程排除项和开发文档检查，无需手动启动专项。若同时修改了测试源码，核验正式回归时对照实际日志和结果包。
- 新流程的准备步骤不稳定时按[专项复测](../../docs/macos-runner.md#专项复测)定位。先在[用例映射](../ci/recheck.py)核对具体方法，翻页、笔迹和导出可分别选 `page-ui`、`ink-ui` 和 `export-ui`，`editor` 也只覆盖指定方法。真机压感、手掌误触与高刷新率另外验收。
