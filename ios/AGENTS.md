# iPhone 与 iPad

本目录的所有测试和构建均由[专用 Mac 工作流](../AGENTS.md#所有代理共用的-mac-测试规则)执行。先查同一提交的现有运行。新界面流程有容易失败的准备步骤时，按[提交和选测](../AGENTS.md#提交和选测)先找能覆盖它的专项。遇到失败先按[界面测试与失败处理](../AGENTS.md#界面测试与失败处理)核对日志和结果包，保留正式合并验证。

- 这是 SwiftUI、UIKit 和 PencilKit 原生客户端。工程和 scheme 保持 `MilesWrite`。应用、单元测试和界面测试各用同名 Xcode 同步目录。直接在对应目录增删 Swift 文件，应用字符串表放在 `MilesWrite/`。仅 Widget、目录外资源、目标依赖和同步例外仍改 `MilesWrite.xcodeproj/project.pbxproj`。局部开发说明须在目标中排除，禁止把夹具、密钥或临时文件放入应用目录。
- 画板界面从 `MilesWrite/App/MilesWriteApp.swift` 进入。持久化见 `MilesWrite/Storage/BoardStore.swift`。游客与登录账户各有独立空间，保留原应用标识、URL scheme、钥匙串和旧版文件类型。
- 参阅[跨端来源表](../docs/compatibility.md)再改图标、工具协议、更新日志或笔刷样例。按[原生本地化](../docs/localization.md)选择功能词表，检查默认表、专表与小组件的实际取词方式。
- 界面用例点击菜单项前应确认它可见且能点击。以 `WritingTests` 的分享流程为例，插入表格后先确认选中状态和页码隐藏，切回画笔再核对页码。保留对系统分享面板打开和关闭的断言。该流程可用 `suite=writing` 复现。
- 在专用 Mac 的 Xcode 27.3 环境按 [iOS 指南](README.md#验证)运行相关 XCTest。共享资源与样例也在该 Mac 检查。模拟器不验证真实压感、手掌接触和高刷延迟。产品变更新增 [原生更新条目](../docs/changelog.md)，发布准备时统一汇总。
