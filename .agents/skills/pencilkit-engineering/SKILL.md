---
name: pencilkit-engineering
description: "开发、修复或审查 Goodnotebility 原生 Apple Pencil、PencilKit、笔刷、书写预测、擦除、套索、双指缩放、画布坐标与笔迹提交；纯菜单设计使用 interaction-design。"
---

# 原生笔迹工程

先读 [iOS 开发入口](../../../ios/AGENTS.md)、[功能索引](../../../docs/architecture.md)的笔输入、选择和导航项，以及[模块边界](../../../docs/module-boundaries.md)的 Canvas、Ink、Storage。

## 定位与实现

1. 固定重现条件：笔/手指/触控板、当前工具、纸型与页面、选区、方向、缩放、手势顺序、是否接触中/抬笔结算中、深浅色。说清应该变化与绝不能变化的对象。
2. 从 `Canvas/CanvasInkInput.swift`、`Ink/PencilTrace.swift`、`Canvas/CanvasGestures.swift` 和 `Canvas/CanvasLasso.swift` 顺调用定位（路径见功能索引，以当前 main 为准）。PencilKit 拥有实时笔迹及预测；PencilTrace 是被动采样/估算属性修正。不要重复渲染预测墨迹或把预测采样当持久笔迹。
3. 核对 UIKit 手势归属、画布与视口坐标、页面/对象身份、当前编辑器、操作状态。单指写入、双指缩放、掌触、文字编辑和套索不能抢占同一操作；取消、系统中断、切换笔或窗口时释放本次状态，不以延时掩盖竞争。
4. 保持原始 `PKDrawing` 和显示用变换/深色笔迹分离，明确世界坐标、视口与 PDF 页坐标的逆变换；保存、导出、重开和撤销比较同一实际笔迹。笔迹与对象混合编辑统一进入现有事务，不新增独立写入路径。
5. 高频输入避免广播整张图、每采样序列化或重建 SwiftUI 层级；UI 只观察必要边沿状态。保持 UIKit/PencilKit 状态的正确隔离，后台只处理安全快照，异步回调复核编辑器与修订身份。若需改写入边界，同时读取 [note-data-integrity](../note-data-integrity/SKILL.md)。

## 验证与交付

- 依据[测试指南](../../../docs/testing.md)和模块边界选择 PencilTests、InkModelTests、BoardTests、WritingTests 中相关用例；覆盖抬笔、手势取消、擦除、撤销/重做、保存重开、PDF/对象隔离，必要时旧笔迹兼容。测试经现有 Mac 工作流运行，不能自行启动模拟器。
- 手掌误触、压感/倾角、Pencil 真正延迟和高刷手感须用真 iPad 验证；没有设备时标记未测。性能任务另读 [ipad-performance-energy](../ipad-performance-energy/SKILL.md)。
- 交付注明事件→实际笔迹→历史→保存的断点、回归用例和结果；不因模拟器通过声称真机体验改善。
