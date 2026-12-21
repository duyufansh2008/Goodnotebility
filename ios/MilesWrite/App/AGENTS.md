# 场景和编辑器

- `MilesWriteApp.swift` 初始化服务、主窗口和只读参考窗口。`EditorScenes.swift` 持有编辑窗口资格，按画布与打开令牌装配 `WritingDesk.swift`。不要从参考窗口创建第二个可编辑状态。书架入口在 `HomeView.swift`。
- 按功能增加命令或局部视图。布局见 Canvas 下的 DeskLayout 和 DeskCanvas，工具栏见 DeskToolbar，弹层路由见 `DeskPresentation.swift`。单次转场状态留在当前编辑器，导入、导出、备份、题卡、助教和搜索交给相应模块。
- `DeskLifecycle.swift` 连接保存、索引、同步和取消。异步结果返回时用 `ownsDeskWork` 复核取消、打开令牌、工作区、笔记、目录、画布与账户世代。写操作另查具体票据、文件权限和修订。页面只读时不得提交。
- `StudyIntents.swift` 接收系统意图，`StudyAccess.swift` 维护授权和工作区请求，`DeskSystemActions.swift` 在允许时分派。保留锁屏、手写内容和标题的独立权限。模拟器准备集中在 `SimulatorLaunch.swift`，须同时满足调试与模拟器条件。

检查 HomeTests、NativeServicesTests、DeskLifetimeTests 和 WritingTests。窗口切换、回听、系统搜索和恢复另查真机行为。
