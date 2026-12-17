# 原生助教与 iCloud Drive 单本备份

本页的「文件」手动导出与[设置 → 账户中的 iCloud 私人自动备份](ICLOUD-AUTO-BACKUP.md)是独立入口。

## 决策与边界

| 路径 | 基线 | 本次选择 |
| --- | --- | --- |
| 助教 | 普通助教依赖配置好的在线提供方／托管管理员模型；OfflineGraph 已可使用本机 Foundation Models 解析作图意图。 | 在原有「AI 模型」设置选择 **Apple 本机模型 / 自定义模型**。不另开聊天窗口。选择按本机工作区隔离，不改动钥匙串。首次使用及旧版升级沿用原在线行为，管理员仍可用原托管模型。 |
| 备份 | 已有分享原生归档与导入，并非 iCloud 自动备份。 | 系统文档挑选器逐次授权；用户明确选择 iCloud Drive 或其他「文件」位置。无需额外 iCloud 签名能力。无定时任务，不保留目录书签。 |
| 未采用 | 自有 ubiquity 容器可以自动定位自己的 iCloud Documents；CloudKit 可同步结构化记录，但不是 iCloud Drive 文件。 | 两种容器方案均需要匹配的开发者配置、权益和签名，还需设计配额、账号切换、冲突和删除传播。默认构建不新增签名权益；另见自动备份的 CloudKit 选配及维护者签名要求。 |

### 如何使用

- 助教标题栏 → AI 模型 → Apple 本机模型 → 完成。回到**同一个助教输入框**，输入文字即可。一次问题使用一次系统会话；只发送本次输入到端侧模型。历史回答仍可在本机回看，但不纳入后续模型提示。可以手动切回「自定义模型」继续用以前保存的接口。
- iOS / iPadOS 26+、系统报告 Apple Intelligence 可用且当前语言受支持时，使用系统默认端侧模型；模型就绪后无需网络。系统太旧、硬件不支持、设置未启用或模型尚未就绪时均不回退到网络。附件、截图、圈选、画板工具和继续其他提供方的半截回答不属于本机文字问答。在线的图形、命名、录音模型路径也不能绕过所选提供方。原有确定性公式或离线路径不受影响。
- 画板名菜单 → 更多操作 → **备份到文件夹（含 iCloud Drive）** → 在系统「文件」中选定目录。每次新建带有名称、时间与 UUID 的单本 .mwpk；不覆盖同目录旧文件。必须完成本机保存后才会取快照。
- 另一台设备的同一菜单 → **从备份恢复为副本** → 选择 .mwpk。协调读取、校验完整归档，在当前空间创建新笔记；不覆盖原本。文件带笔迹、可编辑页、内嵌 PDF／录音；不是整个资料库或账号镜像，不含密钥、聊天数据库或私人资源目录。
- 目标可能是 iCloud、本机或其他文件提供方。写入成功**不等于**对方服务器已收到；若处于离线状态，请在「文件」确认上传完成，再从另一台设备恢复。若没有 iCloud Drive 位置，在系统中检查登录和 Drive 设置，或改选本机目录。

### 实现与验收

1. 先通过工作区偏好在发送入口选择唯一提供方。Apple 路径没有网络依赖，先拒绝不支持的输入，再创建短生命周期本机会话；不读取 API 密钥或调用工具。提交回答前重验工作区、账号代次、画板、提供方及取消状态。已标记的本机问答不进入其他提供方的对话历史。
2. 写入使用当前画板可携式编码而非拷贝私有存储文件。编码后须通过外部归档验证。取得安全作用域后使用 NSFileCoordinator，在所选目录中先写暂存文件，再以非覆盖的移动操作发布最终文件。恢复时协调读取独立快照、限制大小、验证格式与资源；创建新笔记前再次检查身份。
3. NativeServicesTests 覆盖旧默认值、双向切换保留原钥匙串配置、提供方互斥、端侧不可用不触发在线路径、拒绝附件／圈选／作图、取消、不同提供方历史隔离、授权失败和释放、同名不覆盖、独立副本、便携录音、拒绝损坏与私有归档。只使用测试工作区和临时本机资料，不连接真实模型服务器或云盘。
4. macOS / Xcode：在 MilesWrite scheme 执行 MilesWriteTests/NativeServicesTests。另用兼容 iPhone/iPad，在模型已下载时开启飞行模式，在正式助教里提文字问题；关闭 Apple Intelligence 后重试并确认不产生网络流量。用测试笔记按上面的路径选 iCloud Drive，验证两端下载恢复；再测试取消、未登录／空间不足、切换工作区、本机目录。Linux 的资源／语法检查不代替这些测试。

参考：[Apple 模型可用性](https://developer.apple.com/documentation/foundationmodels/systemlanguagemodel/availability-swift.enum)、[系统模型语言](https://developer.apple.com/documentation/foundationmodels/systemlanguagemodel/supportslocale(_:))、[LanguageModelSession](https://developer.apple.com/documentation/foundationmodels/languagemodelsession)、[文件夹选择授权和书签](https://developer.apple.com/documentation/uikit/providing-access-to-directories)、[NSFileCoordinator](https://developer.apple.com/documentation/foundation/nsfilecoordinator)、[ubiquity 容器](https://developer.apple.com/documentation/foundation/filemanager/url(forubiquitycontaineridentifier:))。
