# 同步和备份

- `CloudAccount.swift` 持有身份、工作区锁和同步资格。Drive 读写见 `CloudDrive.swift`，变更依据与冲突见 `CloudCheckpoint.swift` 和 `CloudMerge.swift`。先校验账户世代与远端版本，再通过 Library 安装。未确认的远端变化不得覆盖本机。
- `DeskBackup.swift` 管当前编辑器的选择和备份任务。文件备份经 Storage 的 NotebookBackup，Drive 恢复见 `DriveV2Staging.swift`，iCloud 任务见 `ICloudAutoBackup.swift`。保留各自的许可、历史和错误处理。
- `NotebookMirror.swift` 只消费已确认的修订。切换账户时丢弃过期结果。禁止按笔记标题重建所有权，也不能在后台默认为用户打开外发。

独立验证 CloudTests、ICloudAutoBackupTests、DriveV2ReplayTests、NotebookMirrorTests 和 InteropTests。离线替身不覆盖真实云端许可与冲突。
