# 更新日志画板

`JournalModel.swift` 校验发布快照，`JournalView.swift` 选择语言并展示，`JournalCanvas.swift` 负责日志笔迹。三语数据由共享来源生成，用户在日志上的笔迹独立存放。保留历史标识和布局锚点，不能用译文或当前顺序替换标识。

新增发布内容从[来源表](../../../docs/compatibility.md)追溯生成流程，避免手改设备快照。检查 JournalTests、SettingsNavigationTests 和共享日志校验，尤其关注重排、切换语言和旧笔迹位置。
