# 设置与诊断

`SettingsScreen.swift` 装配设置页面，偏好交给相应功能服务。`SystemPreferences.swift` 管 Spotlight、接力和小组件的显式授权，应用侧 StudyAccess 执行。禁止将标题许可扩展到正文或录音，停用后要核对旧索引。

`PerformanceDiagnostics.swift` 和 `DeviceReport.swift` 生成可审阅的诊断信息，避免混入用户内容。版本提示见 `VersionSettings.swift` 与 `ReleaseNotice.swift`。历史恢复经 Library 操作，不能在视图中直接改索引。

检查 SettingsTests、SettingsNavigationTests、NativeServicesTests。重点复核无障碍名称、旧偏好、账户切换和系统权限回退。
