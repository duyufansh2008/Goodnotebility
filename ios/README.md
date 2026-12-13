# Miles Write for iOS

[更新日志](CHANGELOG.md) · [自动构建](https://github.com/duyufansh2008/milesbar-write/actions/workflows/ios.yml)

## 开始使用

用 Xcode 26.3 打开 `ios/MilesWrite.xcodeproj`，选择 MilesWrite scheme。支持 iOS 和 iPadOS 17 及以上版本。SwiftUI、UIKit 和 PencilKit 负责工作区，未嵌入网页。Swift Package Manager 按项目中的固定提交拉取 [SwiftMath](https://github.com/mgriebling/SwiftMath) 和 [ZIPFoundation](https://github.com/weichsel/ZIPFoundation)，分别用于本地公式排版和 Office 容器读写。

- 默认 Apple Pencil 落笔，单指平移。点手指图标后可单指书写，双指平移和捏合。再次点画笔调整笔型、粗细、颜色。停笔约 0.44 秒再松开尝试整形。工具栏箭头切换到对象选择和移动，双击对象打开。
- 从左上角菜单管理画板、查看指南或备份文件。默认保存在本机 Application Support 目录，原生快照保留 PencilKit 笔迹、对象、页面批注、视野与工具参数。切换画板前保存。首次运行会识别 0.1 的 Notebook.mwpk。卸载应用会清除本机资料，重要内容请定期另存原生备份。
- 助教要在联网和授权后使用，只有主动提问、请求命名或设置备份时才向相应服务提交内容。手写文字识别在本地运行，默认关闭。请在账号面板手动选择需要上传的画板。详见[云服务配置及回滚](../docs/ios-cloud.md)。
- 书写、预览和备份采用不同的执行路径。PencilKit 绘制真实笔划，Core Animation 仅更新短暂的预测笔尖和悬停标记。画板按视野装卸文件图层，后台队列串行编码快照。刷新回调统计仅在用户启用采样时工作，无法据此推断真实笔尖延迟。

## 兼容范围

| 功能 | 当前边界 |
| --- | --- |
| Apple Pencil | 双击、挤压依照设备与系统偏好切换工具或调出面板。侧旋用于读取角度和悬停投影。系统自行处理硬件特性，不承诺无法访问的私有接口。Apple Pencil Pro、手掌误触、压感、耗电与持续帧率仍需真机检验。 |
| 画板 | 使用有限的可滚动范围。原生 .mwpk 是备份首选。跨端 .mileswrite 导入 v1–5，导出 v4，单个导出文件上限 256 MiB。原生笔刷、擦除边界和分页样式转换后可能有差异。大文件还受设备内存和单项限制。 |
| 阅读与编辑 | Excel 导入首张工作表的已有值。Office 版式与视频编码依赖系统预览能力。PDF 批注按笔划中心归页，导出会重建页面，可能丢失原始表单、链接或数字签名。仅有一个 PDF 时优先导出它及批注，其他情况可选中一个 PDF 或导出当前视野。 |
| 搜索和助教 | 本机识别采用 Apple Vision。原生支持部分交互题、公式和图表语法，未支持的语法显示原文。模型服务、Google 登录和真实 Drive 往返需在线验证。部分动态错误信息仍显示简体中文。 |
| 账号与备份 | 离线画板保存在本机，退出账户不会清除这些画板。可手动拉取为独立副本。自动备份为用户选择的画板单向追加，发现冲突会暂停，目前不自动合并多端并发编辑。 |
| 发行 | 所有预览版默认未签名，不可直接安装。当前不会上传 App Store 或 TestFlight。 |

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
