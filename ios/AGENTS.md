# iPhone 与 iPad

本目录的所有测试和构建均由[专用 Mac 工作流](../AGENTS.md#所有代理共用的-mac-测试规则)执行。并行代理先查同一提交的现有运行。

- 这是 SwiftUI、UIKit 和 PencilKit 原生客户端。工程和 scheme 保持 `MilesWrite`。改动文件位置或增加 Swift 文件时检查 `MilesWrite.xcodeproj/project.pbxproj` 的文件引用和目标成员。
- 画板界面从 `MilesWrite/App/MilesWriteApp.swift` 进入。持久化见 `MilesWrite/Storage/BoardStore.swift`。游客与登录账户各有独立空间，保留原应用标识、URL scheme、钥匙串和旧版文件类型。
- 参阅[跨端来源表](../docs/compatibility.md)再改图标、工具协议、更新日志或笔刷样例。新增本地化字符串时核对对应的 xcstrings。
- 在专用 Mac 的 Xcode 27.3 环境按 [iOS 指南](README.md#验证)运行相关 XCTest。共享资源与样例也在该 Mac 检查。模拟器不验证真实压感、手掌接触和高刷延迟。产品变更写入 [iOS 更新日志](CHANGELOG.md)。
