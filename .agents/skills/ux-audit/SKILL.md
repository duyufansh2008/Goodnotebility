---
name: ux-audit
description: "用户提出 Goodnotebility 原生体验审计、UX audit、路径走查、改进机会调查时使用；不代替明确需求的实现或独立验收。"
---

# 用户体验审计

先读 [产品原则](../../../PRODUCT_PRINCIPLES.md)和[用户旅程](../../../docs/product/USER_JOURNEYS.md)。

1. 冻结 Git 提交、环境、设备/输入、账户权限与合成资料。按学生目标列入口和可见、可持久的完成终点，再核对当前源码和实际画面；已有[审计记录](../../../docs/product/UX_AUDIT.md)是历史线索，不直接当今天的结论。
2. 能经授权获得画面时记录每步脱敏截图及同构建依据；受阻就写明源码走查，不模拟观察。审计时不边审边改代码或启动额外模拟器。
3. 用 [cognitive-load](../cognitive-load/SKILL.md) 对同目标路径比较，另列首次发现、失败/取消后恢复、可访问替代与全局一致性。保留必要授权、原件与可恢复性。
4. 每项报告：目标、现有过程、精确文件/画面、原因、方案、前后计数或候选估算、风险、验收步骤、证据级。区分确定缺陷、待验证和偏好；先提出最窄高价值改动，查是否已有 Issue/PR。

实现明确需求转 [ipados-product-design](../ipados-product-design/SKILL.md)，独立验收转 [design-qa](../design-qa/SKILL.md)。本 Skill 不改变任务授权、CI 条件或发布权限。
