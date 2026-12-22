---
name: apple-hig
description: "设计或修改 iPad 原生导航、工具、手势、键盘、VoiceOver、辅助功能、窗口、SwiftUI/UIKit 系统控件、Liquid Glass 时使用；不逐项强制翻新 UI。"
---

# 原生平台规范

先读 [产品原则](../../../PRODUCT_PRINCIPLES.md)，核查当前 Apple [iPadOS HIG](https://developer.apple.com/design/human-interface-guidelines/designing-for-ipados) 与任务相关 API 官方文档；若无法查证新版 API，沿现有兼容实现并说明限制。

- 优先复用现有原生框架、控件、视觉层级和熟悉反馈，考虑课堂一手 Pencil、一手轻触。系统动态效果及 Liquid Glass 仅在适合的界面使用，考虑可用版本、低电量、透明度、减少动态效果及视觉回退，不要求全量使用。
- 常用动作不能只有隐藏手势；保持键盘、触控、鼠标、Pencil 与 VoiceOver 可达性，紧凑窗口及大字号仍保留发现路径、阅读和焦点顺序。局部文案按[原生本地化](../../../docs/localization.md)进入正确词表。
- 以状态和语义测试而非静态尺寸/标签宣称可达。实际多任务、读屏、Apple Pencil 的真实输入手感需对应设备验证。改手势归属读 [interaction-design](../interaction-design/SKILL.md)，改原生墨迹读 [pencilkit-engineering](../pencilkit-engineering/SKILL.md)。

对照[体验待办](../../../docs/product/UX_BACKLOG.md)的验收路径。交付列出使用的原生 API/系统限制、回退和证据；不改变 CI 或发布授权。
