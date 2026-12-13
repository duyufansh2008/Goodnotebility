# Miles Write for iOS

[更新日志](CHANGELOG.md) · [自动构建](https://github.com/duyufansh2008/milesbar-write/actions/workflows/ios.yml)

## 开始使用

用 Xcode 26.3 打开 `ios/MilesWrite.xcodeproj`，选择 MilesWrite scheme。支持 iOS 和 iPadOS 17 及以上版本。SwiftUI、UIKit 和 PencilKit 负责工作区，未嵌入网页。Swift Package Manager 按项目中的固定提交拉取 [SwiftMath](https://github.com/mgriebling/SwiftMath) 和 [ZIPFoundation](https://github.com/weichsel/ZIPFoundation)，分别用于本地公式排版和 Office 容器读写。

- 启动直接显示「我的画板」。游客可离线使用。左上角品牌菜单可以回到介绍和试写页。更新后，旧版画板都留在游客目录。登录后需要原有画板时，从账号面板选择复制，原件保留。切换账号会保存当前画板，新账号的画板独立存放。共用设备的其他使用者仍可进入游客目录。
- 默认 Apple Pencil 落笔，单指平移。再次点铅笔可开启手指书写，随后双指平移和捏合。再次点当前工具调整粗细和颜色。停笔约 0.45 秒尝试整形。工具栏箭头切换到对象选择和移动，双击对象打开。
- 从左上角菜单管理画板、查看指南或备份文件。默认保存在本机 Application Support 目录，原生快照保留 PencilKit 笔迹、对象、页面批注、视野与工具参数。切换画板前保存。首次运行会识别 0.1 的 Notebook.mwpk。卸载应用会清除本机资料，重要内容请定期另存原生备份。
- 助教要在联网和授权后使用，只有主动提问、请求命名或设置备份时才向相应服务提交内容。手写文字识别在本地运行，默认关闭。请在账号面板手动选择需要上传的画板。详见[云服务配置及回滚](../docs/ios-cloud.md)。
- 书写、预览和备份采用不同的执行路径。主画板默认书写使用 UIKit 的合并触点、预测触点和估计属性更新，Core Animation 按 64 个点一段更新活动笔迹。抬笔时用预览轮廓约束可编辑 PKStroke，防止端点因换笔刷变粗。设置 → 性能可以开启 Metal 实时笔迹，预热、资源不足或省电时沿用系统图层。画板按视野装卸文件图层，后台队列串行编码快照。刷新回调统计仅在用户启用采样时工作，无法据此推断真实笔尖延迟。

## 网页对照与端侧模型

- Web 基线为 `68711e62b8df`。用 `node ios/ci/icons.mjs --check`、`node ios/ci/journal.mjs --check` 和 `bun ios/ci/check-ink-model.ts` 核对原始 SVG 路径、三语更新日志和轨迹样例。App 内不运行这些脚本。更新网页内容后分别重新生成资源和数值样例再运行 XCTest。
- 搜索默认关闭。按需从 `https://miles.bar/write/search-v1/` 下载 PP-OCRv5 或 PP-OCRv6 检测、PP-OCRv6 识别和词典文件，校验长度和 SHA-256 后本机推理。下载需要联网，测试在模拟器本地生成数字和汉字图片。通过测试不能推导任意手写输入的准确率。
- 设置 → 搜索可选增强识别，首次完整下载约 159.86 MB。使用 PP-OCRv6 Medium 检测和两种尺寸识别模型交叉复核。进度仅计算本次需要下载的文件，显示实际已收字节、总量和速度。已通过校验的文件复用。完成后离线处理文字、笔迹和索引。
- 设置 → 性能的预测轨迹预览使用最近五个实测点，结合系统预测和[本机运动模型](ci/trajectory/README.md)预览短时笔尖位置。模型随 App 提供，不做手写转文字。急转和停顿等情况下可以不预测，预测点不会用于存档。低电量模式下停用。
- 原生推理依赖固定版本的 [ONNX Runtime 1.24.2 镜像](https://github.com/Ixznixh/onnxruntime-swift-package-manager/tree/92eb129e6dda3c89a6194acceb42ce84d0ae52a8)。原始 Swift 包下载源在开发环境不可用，镜像使用原始二进制校验值。依赖说明见 [第三方许可](MilesWrite/ThirdPartyNotices.txt)。
- 原生玻璃、字体排版、PencilKit 终笔、套索与橡皮和浏览器引擎存在差异。首页示例与文档阅读器保留 PencilKit 的书写路径。模拟器不能代替真机测试压感、触觉、屏幕响应或持续书写的能耗。
- 画一个紧凑的小圈并按住，看到收拢动效和助教徽标后继续按住可唤起助教。默认不发送截图。仅在设置 → 画板单独打开「继续按住，发送画布截图」后才自动提交，提示出现后松手可取消。上一版已主动允许截图的设备沿用该选择。语音朗读、检索、重命名和导出历史会话均为本地操作。联网提问时仅对明确选择的视频提取最多两帧。
- 网页的公开更新日志从首方静态文件 `/write/journal-v1.json` 刷新，离线保留内置版本和已验证的缓存。静态文件只包含发布条目。原生版本的更新说明单独记在 [CHANGELOG.md](CHANGELOG.md)。
- Google 登录使用系统授权窗口及本站一次性票据。线上入口已经启用。授权和 Drive 需要网络，首次无账号打开书架不请求登录。

## 兼容范围

| 功能 | 当前边界 |
| --- | --- |
| Apple Pencil | 双击、挤压依照设备与系统偏好切换工具或调出面板。侧旋用于读取角度和悬停投影。系统自行处理硬件特性，不承诺无法访问的私有接口。Apple Pencil Pro、手掌误触、压感、耗电与持续帧率仍需真机检验。 |
| 画板 | 使用有限的可滚动范围。原生 .mwpk 是备份首选。跨端 .mileswrite 导入 v1–5，小文件导出 v4，较大文件使用 v5 分块。v5 最多 2 GiB，单个数据块最多 256 MiB。原生笔刷、擦除边界和分页样式转换后可能有差异。大文件还受设备内存和单项限制。 |
| 阅读与编辑 | Excel 导入首张工作表的已有值。Office 版式与视频编码依赖系统预览能力。PDF 批注按笔划中心归页，导出会重建页面，可能丢失原始表单、链接或数字签名。仅有一个 PDF 时优先导出它及批注，其他情况可选中一个 PDF 或导出当前视野。 |
| 搜索和助教 | 本机识别可选与网页相同的 PP-OCRv6 Small 或 Medium，另有增强识别和 Apple Vision。原生支持部分交互题、公式和图表语法，未支持的语法显示原文。模型服务、Google 登录和真实 Drive 往返需在线验证。部分动态错误信息仍显示简体中文。 |
| 账号与备份 | 离线画板保存在本机，退出账户不会清除这些画板。可手动拉取为独立副本。按会话、按画板开启备份。前台约每 30 秒检查云端，上传前再检查变更。冲突暂停并提示另存，不自动合并并发编辑。 |
| 发行 | 所有预览版默认未签名，不可直接安装。当前不会上传 App Store 或 TestFlight。 |

- 文件导入后可点按或拖动半透明预览选择位置。视频在对象选择模式下点按播放，需 AVFoundation 支持格式。EPUB、Word、PPT 的分页批注保存在原生备份，导出 PDF 基于可用的页面预览。遇到跨端文件不能表达的独立批注时会提示改用原生备份或 PDF。
- 外接键盘可用 P、H、E、V、L、T 切换铅笔、荧光笔、橡皮、选择、套索和文字。方向键切换对象，回车编辑，删除键移除，Esc 收起面板或取消选择。套索框右下角可以缩放选择。
- 大型画板请先另存 .mwpk。请在同一台 iPad 上分别验证 60/120 Hz、斜笔急转、静止后抬笔、预测开关、Metal 开关、手掌接触、长笔画、套索和局部擦除。设置中的帧统计可分享，数据仅含刷新间隔分布。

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
