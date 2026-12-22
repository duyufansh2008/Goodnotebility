# 模块边界与测试入口

先在[功能索引](architecture.md)确认平台，再按本表找拥有状态的模块。目录表示同一应用目标内的职责边界。对外提供命令、只读值或不可变快照，优先让写入和取消留在其所属模块。不要为隔离而复制一份可变笔记。改动路径下有 `AGENTS.md` 时继续读取局部约定。

| 目录 | 数据来源、所有权和主要出口 | 关联 XCTest |
| --- | --- | --- |
| [App](../ios/MilesWrite/App/) | 应用场景持有 Library 和账户。编辑器按当前笔记装配画布，系统请求须重新确认打开权 | DeskLifetimeTests、HomeTests、NativeServicesTests、SettingsTests |
| [Canvas](../ios/MilesWrite/Canvas/) | 控制器持有原生画布、撤销历史和编辑快照，变更统一进入 BoardStore。读取渲染层不能绕过事务直接改正文 | PencilTests、BoardTests、WritingTests |
| [Ink](../ios/MilesWrite/Ink/) | 从工具配置和 PencilKit 输入生成笔迹，网页兼容表示只在交换边界转换 | InkModelTests、PencilTests、WebInkTests |
| [Storage](../ios/MilesWrite/Storage/) | Library 管索引和工作区，BoardStore 持久化正文，录音会话管理未提交的媒体。恢复须保留原件 | StorageTransactionTests、BoardTests、InteropTests、CloudTests |
| [Documents](../ios/MilesWrite/Documents/) | 校验文件输入，生成待插入对象或只读渲染结果。经编辑器校验后提交，清理本次临时副本 | DocsTests、InteropTests、WritingTests |
| [Assistant](../ios/MilesWrite/Assistant/) | 按授权构造请求，题目本按工作区存储。经确认的草稿走画布编辑命令，不能直接写入笔记文件 | AssistantSessionTests、AssistantTests、TutorContextTests、TutorPracticeTests、TutorSourcesTests、TutorStudioTests、TutorRevealDraftTests |
| [Sync](../ios/MilesWrite/Sync/) | 账户管理登录和同步权限。Drive、iCloud 和镜像消费各自获准的版本，安装前复查工作区、修订和目标 | CloudSessionTests、CloudTests、DriveV2ReplayTests、ICloudAutoBackupTests、NotebookMirrorTests |
| [Search](../ios/MilesWrite/Search/) | 本机索引来自已保存的可读笔记，维护可丢弃的派生数据。识别和系统公开标题各自检查授权 | SearchTests、NativeServicesTests |
| [Settings](../ios/MilesWrite/Settings/) | 用户偏好和明确授权传给相应服务。诊断输出过滤笔记内容，恢复经 Library 执行 | SettingsTests、SettingsNavigationTests |
| [Journal](../ios/MilesWrite/Journal/) | 从生成的多语言快照读取更新，用户笔迹按稳定锚点存放 | JournalTests、SettingsNavigationTests |

各模块的 [原生本地化](localization.md) 由 LocalizationTests 和静态词表检查覆盖。[工程健康报告](engineering-health.md)提供文件交叉与模块依赖线索。表中测试是定位入口。正式范围取决于[测试规则](testing.md)、实际合并差异和工程成员。检查方法见[单元与集成测试](../ios/MilesWriteTests/)及[界面测试](../ios/MilesWriteUITests/)。调试夹具只在所属目标及允许的编译条件下使用。

## 依赖方向

- 只读投影、模型和工具定义可以复用。上传、历史、保存和导出必须通过有权处理它的服务。观察到两个目录互相引用类型时，先区分数据结构、回调和实际所有权。新增反向调用优先改成窄回调，不保留整个上层控制器。
- [网页](../src/AGENTS.md)负责浏览器 UI、本地存储和识别。[服务端](../server/AGENTS.md)处理授权、访问与请求边界。共同协议和无平台副作用的转换放在 [shared](../shared/)。修改格式或派生产物先读[兼容规则](compatibility.md)。
- [原生 CI](../ios/ci/)持有 XCTest 选择与结果清单。[工程工具](../tools/ci/)处理差异、合入顺序和回执验证。未知来源、范围不明和高风险改动保留完整验证。不要为了命中缓存修改数据或风险边界。
