# 大型本机笔记的打开流程

## 默认行为

编辑器先读取主文件与增量笔迹文件的版本信息。两份文件合计超过 8 MiB 的本机笔记由后台串行读取，等待期间显示进度并禁止落笔。这个界限与 iPad 对照窗口复用小型笔记的上限相同。它依据文件大小选择读取方式，无法预测外部 PDF、解码内存或首笔延迟。新建笔记、小文件和错题板保留原来的首次同步读取。

打开前后核对两个文件的版本，安装前再次核对。只对版本变化重试，首次读取在内最多三次。继续变化时显示「笔记正在更新，请重新读取」，保留待处理的导入和跳转，不提示恢复旧备份。稳定版本的解码错误仍按原有损坏流程处理。退出、锁定或切换账户会取消当前读取，迟到结果必须通过控制器、工作区、笔记与账户代次检查。

只有完整的 `BoardStore.load()` 结果能进入可写画布。原有的增量笔迹回放、保存版本校验、撤销、导出和同步继续使用整本笔记。默认设置下不写入预览数据。

## 可选的只读分页预览

在开发环境传入启动参数 `-PagedNotebookOpeningWindow YES`，完整保存一次符合条件的本机笔记，关闭后重新打开。此选项默认关闭。旧存档、权限不匹配、存在增量笔迹、预览无效或覆盖不了整个视口时，都直接等待完整读取。预览没有编辑能力。

- 仅考虑 24 至 1,024 张实页、最多 32,768 笔和 2,048 个对象的笔记。局部保存阅读位置所在页及前后相邻页，最多 384 笔、8,192 个点、16 个对象。局部笔迹编码不超过 768 KiB，媒体合计不超过 2 MiB。
- 私有主文件中的可选字段保存页标识、局部笔迹及对象位置。媒体仍取自原对象或已验证的共享 PDF。偏好设置的八个槽只记录归属摘要、存档标识和文件版本。便携导出不包含该字段。
- 调整窗口或旋转屏幕后，缺少任何可见实页都会停止绘制预览。读到版本冲突时清除旧画面，等待整本重读。

## 验证与限制

[Python 检查](ci/test_paged_opening_retry.py)分别标注参考模型和静态源码约束。以下五组模型场景与 XCTest 分开记录。仅按实际运行过的 Swift 路径统计客户端行为。

| 模型场景 | 可驱动的 Swift 用例与边界 |
| --- | --- |
| 版本变化后稳定 | [OpeningRevisionChanges](MilesWriteTests/BoardTests/OpeningRevisionChanges.swift) 的 `testOpeningInstallsOnlyTheReplacementAfterARevisionChanges` 检查编辑器只发布新版本，恢复对象和笔迹 |
| 新版本损坏或缺失 | 同文件的 `testOpeningKeepsCorruptReplacementAndRefusesEdits` 检查真实坏文件、禁写与原件保留。缺失错误由 [PagedOpening](MilesWriteTests/BoardTests/PagedOpening.swift) 的 `testOpeningSnapshotSeparatesRevisionChangeFromStableCorruptOrMissingData` 在快照层验证 |
| 旧版本损坏且版本已变 | 同一快照测试注入错误，确认版本冲突优先。未在编辑器中串联损坏和恢复 |
| 持续变化 | `testOpeningCountsInlineReadTowardRetryLimitAndWaitsForExplicitRetry` 从同步读进入异步重试，核对三次上限、待导入状态和手动重试 |
| 取消或所有者变化 | `testLargeOpeningWaitsForWholeRevisionAndDiscardsCancelledOrLockedReads` 检查真实取消和锁定，尚未覆盖恰好第二次读取时换人 |

新用例在 Debug 模拟器用合成录音触发解码中途的文件替换，只读写 XCTest 自己的临时目录。真机还需核对分屏、锁定、首笔、内存峰值和耗时。

原草稿 [9cf97f3](https://github.com/duyufansh2008/Goodnotebility/commit/9cf97f341ff12952866d1b6eec6f304c529efd5e) 的分片写入实验在 Apple 运行时无法保证拆页重组后的原生笔迹字节一致。[当时的两项测试](https://github.com/duyufansh2008/Goodnotebility/actions/runs/50252183700) 走了只读回退。这次不引入该实验数据库或第二套写入、撤销和恢复流程。若要实现按页写入，还需证明整本笔序和未知字段无损，并验证跨页橡皮、套索、撤销、迟到笔迹与强制退出恢复。
