---
name: note-data-integrity
description: "处理笔记存储、自动保存、撤销、文件格式、恢复、备份、同步、账户隔离、附件、搜索索引、PDF 原件及 AI 写回等数据安全或隐私改动；审查写入与授权边界。"
---

# 笔记数据完整性

先读 [模块边界](../../../docs/module-boundaries.md)、[跨端兼容](../../../docs/compatibility.md)。改本机持久化时再读 [提交边界](../../../ios/NOTEBOOK-COMMIT-BOUNDARY.md)、[变更集](../../../ios/NOTEBOOK-CHANGESETS.md)；涉及外发同时读 [smart-defaults](../smart-defaults/SKILL.md)。

## 开工检查

- 写下数据来源、所有者、目标、工作区/账户世代、笔记 ID、编辑器会话、版本/文件回执；区分内存草稿、确认的本机版本、派生索引、备份、远端确认和外部文件。
- 从功能索引找 Library、BoardStore、CanvasSaving、BoardArchive、Sync、Search 或对应文档/助教入口。只读投影、搜索、预览、共享或助教不能绕过拥有者直接写回；既有兼容格式、稳定标识、本机搜索隐私和账户隔离不降级。

## 实施约束

1. 后台先生成不可变快照；每次异步返回、授权撤销、锁屏、窗口关闭/换本、冲突或账号切换重新核对身份。过期回调只能释放本次临时资源，不接管新版状态、权限或光标。
2. 按现行事务检查精确的 checkpoint/journal 文件对和回执；完整写入再发布索引、派生变更及成功状态。不复用其他写入者的回执，不将不完整恢复报成功。保持同次笔迹和对象的撤销语义。
3. 恢复创建副本、保留原件；导入临时资源只清理本次所有文件；远端删除/冲突/重复事件、断网补传、媒体缺失、空间不足、过期索引必须有安全回退。不能以重新评估旧文件或无界缓存为由抹去用户数据。
4. 对外发请求区分本机与外部、接收方及准确范围；确认、预览与实际请求绑定同一冻结方案并持续核验；旧授权不等于扩大范围。测试只用合成数据和隔离服务，不记录密钥、笔记、个人信息或真实账户。

## 回归与证据

- 由真实差异选 StorageTransactionTests、BoardTests、InteropTests、CloudSessionTests、CloudTests、DriveV2ReplayTests、ICloudAutoBackupTests、NotebookMirrorTests、DocsTests、SearchTests 或对应助教用例（见模块边界）；正常往返之外覆盖中断、失败重试、过期回调、不同账号、冲突写者、旧格式及原件不变。
- 存储、恢复、同步、账户及外发授权等高风险改动按 [Mac 规则](../../../docs/macos-runner.md)单独完整验证。模拟器不能证明真实云端、物理断电或硬件故障。
- 交付列出写入前置条件、提交失败后原版本状态、回执更新点、测试与未测范围；若仍可能丢档、跨账户或无授权外发，视为阻塞，不能以视觉改善抵消。
