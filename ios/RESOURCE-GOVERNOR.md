# 书写时，哪些任务要让路？

`App/LocalWorkScheduler.swift` 是进程级的协作调度器，不是新的后台服务或线程池。它不控制系统 CPU/GPU 百分比，也不改变 PencilKit 的出墨、动画、屏幕刷新率或笔迹质量。

| 工作 | 准入规则 |
| --- | --- |
| 实时书写、当前视口缺失的 PDF 页、可见页批注变化、用户存盘 | 不等待投机任务许可。主画布沿用输入边缘信号；日记和 PDF 批注也从 PencilKit 的开始/结束回调报告状态，不遍历每个笔迹采样。 |
| 屏内 PDF 单纯提高分辨率 | 保留现有图像，在原有缩略图准入点等待。没有可显示图像或批注已变化时不走这个等待。 |
| 屏外邻页预热 | 只在原有预留带内考虑，同时最多放行一个邻页任务。遇到书写、录音或识别、节能、系统温热或内存恢复期暂停。等待中的页进入视口后直接按可见需求处理；主动拖动、惯性滚动或捏合缩放期间保留原来的提前绘制带，避免把即将进入视口的页当作闲时任务。离开预留带就取消。 |
| 可选的自动 OCR 引擎准备 | 与邻页共用最低优先级。Vision 无外部引擎要预热；用户明确重试不受这道新增准入限制，仍执行原有设备保护检查。OCR/索引已有按批次检查和释放逻辑。 |
| 其他后台工作 | 书架维护、转录、摘要和练习保留各自现有检查点。手动同步/导出、录音采集和用户发起的 AI 操作不增加新闸门；Spotlight 撤权/清理也不排在投机任务后面。 |

系统温度先取样再订阅变更；温度和系统节能值在通知到达时更新。UIKit 内存告警由进程统一接收，不再随窗口数量重复清理缓存。约束解除后，等待的任务按批次重新检查；输入、取消、视图切换时都可能发生状态变化。因此用实际需求与许可控制准入，不能只给任务换一个 `TaskPriority`。等待系统状态解除不轮询，只有可能消失的弱输入/录音对象共享一个兜底唤醒。已经在同步绘制的一个 PDF 栅格不能被抢占；转为可见也不是对帧时延的绝对保证。

系统关屏后的维护仍然由已有的、用户自选的 `OfflineMaintenance` 请求 `BGProcessingTask`；系统决定是否及何时启动。未新增 entitlement、权限弹窗或遥测。

## 真机验收（未执行）
- 一边手写一边拖到相邻讲义页，分别检查无图、仅清晰度变化、刚修改批注三类页面。
- 在日记和 PDF 批注中长写，然后结束笔划；检查等待的自动索引/预热恢复，且保存、导出及录音没有新增等待。
- 用双窗口、低电量模式、内存告警以及取消/关闭文档重复前两步。比较相同文档和笔迹负载的能耗、帧时间与丢帧；本变更没有实测百分比。

依据：[Apple：热状态变化](https://developer.apple.com/documentation/foundation/processinfo/thermalstatedidchangenotification)、[UIKit 内存告警](https://developer.apple.com/documentation/uikit/uiapplication/didreceivememorywarningnotification)、[Swift TaskPriority](https://developer.apple.com/documentation/swift/taskpriority)、[BGTaskScheduler](https://developer.apple.com/documentation/backgroundtasks/bgtaskscheduler)。
