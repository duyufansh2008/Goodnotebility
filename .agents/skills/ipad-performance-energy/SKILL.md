---
name: ipad-performance-energy
description: "调查或优化 iPadOS 原生书写延迟、掉帧、卡顿、启动、PDF/搜索、内存泄漏、CPU/GPU/能耗、低电量及长时运行性能；需要可重复的 profiling、基线与回归证据。"
---

# iPad 性能与能耗

先读 [功能索引](../../../docs/architecture.md)、[模块边界](../../../docs/module-boundaries.md)、[测试指南](../../../docs/testing.md)。网页渲染性能改动另按 [GPU 渲染说明](../../../docs/gpu-rendering.md)，不可把网页结果外推到原生。

## 从问题到测量

1. 选一个可复现任务，例如连续短笔、长时课堂书写、大 PDF 翻页、快速缩放、重开书架或同步期间落笔。固定 Git SHA、同类构建配置、设备/OS、文档大小、笔画数量、缩放、刷新率条件、低电量模式、温度、屏幕亮度和后台负载。记录测量位置、单位、样本数，预热后多轮交替比较。
2. 先沿真实调用链定位：输入→主线程/SwiftUI 更新→PencilKit 与图块/PDF 渲染→历史与持久化→后台同步。查看现有采样器、日志及 Instruments（Time Profiler、Allocations/Leaks、System Trace 或 Energy Log等符合当前 Xcode 的工具）。只有经授权的现有工作流或设备测量可执行；不要在开发机擅自打开模拟器或修改诊断服务。
3. 区分卡主线程、任务等待、重绘/布局、复制/解码、GPU 和存储 I/O。Frame 回调间隔、CPU 耗时、像素提交与笔尖到物理出光是不同指标。CPU/GPU 下降不能直接换算整机电池节省。
4. 优先最小证实优化：合并非关键更新、窄化观察、使非交互工作可取消/限频、限制缓存和并发、复用不可变快照。实时墨迹、持久化、授权和完整回归不降级；保留系统低电量策略和必要的视觉/无障碍回退，避免新增持续轮询或无界缓存。

## 交付证据

- 出示基线与修改后同口径 P50/P95/P99、样本数、峰值/稳定内存、帧/CPU/GPU或实际功耗；只有证据支持才给百分比，列出尾部回退、测试环境与噪声。源码分析仅称假设；CI/模拟器仅称其范围内结果。
- 同时验证连续书写、擦除/撤销/重开、后台任务及数据安全。真实 Apple Pencil 延迟、物理刷新率、耗电和热稳定须在相同实体 iPad 实测；无硬件或正式测量权限时附可执行测量方案，明确未测。
- 若修改 PencilKit 输入，读 [pencilkit-engineering](../pencilkit-engineering/SKILL.md)；若修改保存、同步或增量索引，读 [note-data-integrity](../note-data-integrity/SKILL.md)。不为提高速度绕开 [Mac 工作流](../../../docs/macos-runner.md)或更改测试断言。
