# iCloud 自动备份

## 产品行为

- 在 **设置 → 账户 → iCloud 自动备份** 中开启。默认关闭，首次开启需确认；使用系统中已登录的 iCloud 账户，不收集 Apple 密码，不通过「使用 Apple 登录」或 Google 身份取得 iCloud 数据访问权。
- 用户当前的 App 工作空间与当前 iCloud 用户同时匹配才会上传。游客空间、应用账号各有独立区域和授权状态，不互相读写；同一 iCloud 账号在另一台设备上需要进入相同的 App 工作空间。游客空间在另一台设备仍对应游客空间，应用工作区则要求相同应用账户。
- Google Drive 画板同步保留原登录、授权和同步流程，仍是独立开关。开 iCloud 不弹 Google 登录，也不写 Google 配置。开 Google 时才开始所需的 Google 登录/Drive 授权，不会在切换到账号工作区时自动迁移游客笔记。
- 自动备份读取已落盘的 checkpoint 和笔迹尾日志，不读当前画布的未保存状态。保存通知去抖 35 秒，持续编辑最多 120 秒检查一次；已确认的同一画板正常修订至少隔 5 分钟再上传。「最近一次获 iCloud 确认」不等于后来所有编辑都已上传。
- 无网络、临时服务错误、配额不足、授权撤销和未配置安装有不同状态。无网络时没有云回执，本机照常保存；再回来/联网时按磁盘状态补传，遵守 CloudKit 退避。App 退到后台只使用 iOS 分配的有限时间；到期或系统挂起后，待下一次进入继续，不承诺被强制退出后仍定时备份。配额不足后需释放空间并重试；本机数据不删。
- 在同页点 **查看 iCloud 备份与恢复副本**，确认后只新增一本，不覆盖原件，也不安装远端修改。关闭开关不删本机或云历史；关闭前已交给 CloudKit 的写入仍可能完成，App 不再提交新的写入。自动备份单本原生归档上限 128 MB（应用限制，不是 iCloud 配额），超限仍可用原有 Files 导出。原手动上传到用户选定 iCloud Drive 文件夹的路径也保留。
- 私人历史不自动删除。备份包含可携式 .mwpk 笔记、笔迹、原生页面、附件及录音，不含 Keychain、聊天数据库、Google 令牌或工作空间其它私有数据。CloudKit 私人库占用该用户的 iCloud 存储配额，不出现在「文件」里；系统存储管理的应用标签、入口和统计更新时间由系统决定，不保证立即出现。

## 选择与维护者配置

iCloud Documents 适合用户管理的云文档，但本机文件写入不等于服务端确认；本方案用 **CloudKit private database + CKAsset**，保存成功及该记录的服务器变更标签/时间才算确认。使用绑定实际账号 ID 的自定义区，将 App 工作区映射到独立 zone（不用可随系统账号变更的默认所有者别名）。记录 ID 绑定笔记、标题和内容哈希；断开前已经上传但本机未收到回执，下一次按同一 ID 查询核对，不新建重复版本。

本 PR **不注册真实容器、不改默认授予的签名权益**。没有配置的安装不会创建 CloudKit 客户端；自动备份显示不可用，笔记、手动备份和自定义/Apple 本机助教不受影响。要启用使用真实 iCloud 的测试/发布构建，维护者需要：

1. 在对应 Apple Developer 团队的显式 App ID `bar.miles.MilesWrite` 上启用 **iCloud → CloudKit**，创建或选择 `iCloud.bar.miles.MilesWrite` 并绑定此 App ID。只给主 App，不给 StudyWidget。确认 `com.apple.developer.icloud-services` 含 `CloudKit`，`com.apple.developer.icloud-container-identifiers` 含该 ID，并保留现有 App Groups 等权限。Xcode 的 Signing & Capabilities 可管理这些；使用自定义签名时也须更新相应 provisioning profile 和随 App 签入的 entitlements。不要只改 Info.plist 而不签入权益。
2. 只给带上述 CloudKit 签名权益的配置设用户自定义构建变量 `GOODNOTEBILITY_ICLOUD_BACKUP_CONTAINER`（由主 App Info.plist 引用），值为 `iCloud.bar.miles.MilesWrite`。此值不是凭据；不要将证书、配置文件或 Apple 账号写入仓库。
3. 在 CloudKit Console 的 Development schema 建 `NotebookBackupV1`，字段 `book`、`title`、`digest` 为 String，`bytes` 为 Int(64)，`archive` 为 Asset。保留私有库默认访问权，不开放公共库/共享区，不需新增查询索引（列表只分页读取该私有 zone 的变更和元数据）。真机验证完成后才由维护者将 schema 部署到 Production，确认两台测试设备指向同一 CloudKit 环境；Development 和 Production 数据互不相通。
4. 用已配置签名的两个测试设备验收。先检查未配置安装可离线书写；再用隔离测试 iCloud 账号、相同 App 工作区及合成笔记验证默认关闭、开启后保存、飞行模式排队而非确认、联网确认、第二台恢复为新副本。另验证换 Apple 账户、系统关闭该应用的 iCloud 权限、空间不足、背景时间结束、个人与游客空间互换、Google 与 iCloud 各自启停、旧手动 .mwpk 路径。不要使用真实用户笔记。

新增 `ICloudAutoBackupTests` 使用 mock 后端和临时笔记覆盖服务端确认、离线/配额/拒权、修订去重与间隔、空间失效阻止写回、跨 Apple 账户授权、Google 配置不变以及恢复为副本。无真实 CloudKit、Google 登录或数据。Linux 做工程引用、语法、资源与 diff 检查；不能替代 Xcode XCTest、签名、真机以及 CloudKit schema 验证。

官方资料：[CloudKit 私有库](https://developer.apple.com/documentation/cloudkit/ckcontainer/privateclouddatabase) · [账户状态](https://developer.apple.com/documentation/cloudkit/ckcontainer/accountstatus(completionhandler:)) · [Zone 所有者](https://developer.apple.com/documentation/cloudkit/ckrecordzone/id) · [CKAsset](https://developer.apple.com/documentation/cloudkit/ckasset) · [配置 iCloud 能力](https://developer.apple.com/documentation/xcode/configuring-icloud-services)。
