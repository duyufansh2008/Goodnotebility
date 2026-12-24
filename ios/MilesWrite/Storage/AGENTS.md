# 本机笔记与书架

先从调用者持有的 `Notebook` 取 `store`，保留当前账户、工作区、笔记和版本。由编辑器交付完整的 `Board` 快照，或经核对的累计增量。不要按显示名称拼路径。

| 修改内容 | 入口与边界 |
| --- | --- |
| 工作区、书架、归档和同步安装 | `Library.swift` 中的 `Library` 在主执行器持有活动笔记。私有 `NotebookIndex` 校验和写入索引，`Library.index(at:)` 只读。仅激活工作区时可以初始化，索引丢失但存在笔记或历史时拒绝重建。 |
| 笔迹比较与快照 | `Board.swift` 中的 `hasPrefix` 和 `cumulativeSuffix` 处理改笔、撤销、变换与累计上限。无法确认原前缀时写完整检查点。 |
| 编解码与附件 | `BoardArchive.swift` 的 `readBackup` 校验独立备份。共享 PDF 和录音只能按原工作区解析。保留旧版本、笔迹分类与本机资源限制，切勿给外部文件附加本机解码上下文。 |
| 读写与故障恢复 | `BoardStore.swift` 负责同一文件的写锁、检查点、增量和前一版。耗时编码在锁外完成，锁内再次比较 `JournalFiles`，提交后才更新恢复指针。旧增量不能跟随新检查点。 |
| 历史和恢复副本 | `LibraryHistory.swift` 负责历史预览与恢复，跨异步边界复查所有权。索引损坏时只准导出可单独读取的备份。`BoardRecovery.swift` 以独占硬链接提交含录音的新副本，回滚只能删除确认属于本次写入的链接。 |
| 分页打开 | `PagedOpening.swift` 的预览只供显示，`PagedOpeningLoader.swift` 负责后台读取。完整版本和编辑器身份都匹配后才能编辑。暂停读取的测试夹具只在调试模拟器可用。 |

同步通过 `Library.installSync` 先核对笔记、版本和可读性，再保存历史。改名时先在同卷暂存索引和完整正文，拿到正文写入锁后再交换索引，保留原索引直到正文发布。交换回调禁止重新进入正文写入锁。安装前冲突时核对两个文件身份并恢复原索引，不覆盖后来替换的文件。只有正文已发布才能更新内存书架。正文与书架仍是两个文件，进程中断窗口见[提交边界](../../NOTEBOOK-COMMIT-BOUNDARY.md)。导入、备份与跨端兼容见[来源表](../../../docs/compatibility.md)。

这些改动按高风险单独验证。查看 `BoardTests` 的抢写、恢复、旧档、共享附件及跨工作区用例，`StorageTransactionTests` 的同步回滚，另查 `CloudTests`、`InteropTests` 和 `ios/ci/test_paged_opening_retry.py`。注入故障仅用调试实例的 `beforeWrite`、`beforeIndexWrite` 或 `beforeSyncTitleSwap`。
