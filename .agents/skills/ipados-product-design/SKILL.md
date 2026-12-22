---
name: ipados-product-design
description: "为原生 iPadOS 笔记功能制定或实现学生任务流程、首页/书架/画布/设置/复习/分享体验和 SwiftUI/UIKit 界面；按阶段选择现有细分 UX Skills，而不是默认重设计全部 UI。"
---

# iPad 产品设计

先读 [产品原则](../../../PRODUCT_PRINCIPLES.md)、[用户旅程](../../../docs/product/USER_JOURNEYS.md)与本次相关[体验待办](../../../docs/product/UX_BACKLOG.md)。现有入口、技术约定和成功终点从当前代码确认，不照搬冻结审计的历史页。

## 设计流程

1. 用一句话写出学生此刻的目标、开始状态、完成后的可验证结果；考虑一节课中连续写、读 PDF、回找、复习和交作业。优先首笔时间、高频路径和异常恢复，而非功能数量。
2. 在当前源码或实际画面定位最小缺口。区分发现问题、已明确需求的实现和独立验收；纯审计先固定基线，仅记录证据，不边审边改。
3. 为新流程先列默认路径、是否需要主动选择、取消及返回/重开状态。复用现有 SwiftUI/UIKit 控件、语义及本地化，尊重系统可用版本和无障碍；减少不必要的参数，不削减必要授权、恢复入口或反馈。
4. 按风险和任务只读相关细分技能：布局/输入/系统组件用 [apple-hig](../apple-hig/SKILL.md)，入口/分类用 [information-architecture](../information-architecture/SKILL.md)，状态/手势用 [interaction-design](../interaction-design/SKILL.md)，默认动作与外发用 [smart-defaults](../smart-defaults/SKILL.md)，降层用 [progressive-disclosure](../progressive-disclosure/SKILL.md)，路径比较用 [cognitive-load](../cognitive-load/SKILL.md)。审计用 [ux-audit](../ux-audit/SKILL.md)；实现之后由独立验收者用 [design-qa](../design-qa/SKILL.md)。
5. 给出最小一致方案、可访问替代、异常与恢复；跨模块改动按职责和依赖拆分，避免将本次功能变成全局改版。不得以第三方界面模板替代既有产品语言。

## 验收

以同一设备、起点、资料、权限和完成终点比较操作、选择、阻塞、等待及误操作恢复。记录具体路径、前后截图或证据链接；模拟器走查和实机结果分开。实际运行由仓库工作流处理，未获得硬件/独立验收时列为待验证，不冒充已完成。
