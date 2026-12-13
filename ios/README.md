# Miles Write for iOS

[更新日志](CHANGELOG.md) · [自动构建](https://github.com/duyufansh2008/milesbar-write/actions/workflows/ios.yml)

## 书写预览版

在 Xcode 打开 `ios/MilesWrite.xcodeproj`，选择共享的 MilesWrite scheme。最低系统为 iOS 或 iPadOS 17，使用 SwiftUI、UIKit 和 PencilKit，无需安装网页依赖或配置服务器。画板范围是 8192 × 8192 点。单指默认平移，点按手指图标可切换到单指书写。双指平移或捏合，也可点右上角的比例。

画板使用原生 PencilKit 格式，存放在 App 的 Application Support/Notebook.mwpk。停笔和视野变化约 450 毫秒后保存，切到后台时也会保存。当前只能保留一块画板。卸载会删除本机数据，暂不支持导出，请勿将唯一一份重要笔记留在预览版中。网页账号、云同步、.mileswrite 文件、文档导入、搜索和 AI 还未接入。

## 验证

在带 iPad 模拟器的 macOS 上从仓库根目录运行以下命令。CI 使用 macos-15 和 Xcode 26.3，模拟器选择脚本需要 jq。

```sh
ios/ci/test.sh
ios/ci/package.sh unsigned
cd ios/build
shasum -a 256 -c MilesWrite-unsigned.ipa.sha256
```

真机验证时请保留同一签名身份和应用标识。先用 Apple Pencil 快速写小字、长曲线，再交替使用双指缩放和单指平移，检查有无误触、断笔或视野跳动。打开单指书写后试画和撤销。移动视野至容易辨认的位置，切到后台再关闭并重启，确认笔迹、中心和倍率恢复。模拟器无法判断压感、落笔延迟或手掌防误触的实际体验。

## GitHub Actions 分发

- 向 main 或 feature/write-ios 推送涉及 ios/ 或工作流的变更，会自动测试并上传未签名 IPA 与校验文件，保留 14 天。
- 推送新的 ios-v* 标签会重新构建，并把未签名包和校验文件放入本仓库的 GitHub 预发布版本。用对应版本的校验文件核对下载包。不要把未签名 IPA 当作可直接安装的应用。
- 工作流进入默认分支后，可从 Actions 手动运行。默认不签名。若在 main 勾选 sign，工作流会自动签名并仅上传 Ad Hoc 构建产物，供描述文件中登记的设备使用。签名失败会终止任务。

### 可选的 Ad Hoc 签名

使用 Apple Developer Program 的 Apple Distribution 身份和对应的 iOS Ad Hoc 描述文件。应用标识为 `bar.miles.MilesWrite`。从仓库的 Settings → Secrets and variables → Actions 添加以下三个加密 secret。仅给受信任的维护者开放工作流写入权限。不要将证书、口令或描述文件写入仓库、日志或聊天。

| Secret | 内容 |
| --- | --- |
| IOS_DISTRIBUTION_P12_BASE64 | 包含签名身份和私钥的加密 .p12，Base64 编码 |
| IOS_P12_PASSWORD | 导出 .p12 时设置的口令 |
| IOS_ADHOC_PROFILE_BASE64 | 对应设备的 Ad Hoc .mobileprovision，Base64 编码 |

脚本在临时 macOS 运行器上校验描述文件，导入临时钥匙串，使用 xcodebuild archive 和 release-testing 导出，检查签名后清理。不会向 TestFlight 或 App Store 提交，不会自动续期或注册新设备。
