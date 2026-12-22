---
name: interaction-design
description: "有状态变化、输入切换、手势归属、选区、焦点、撤销、异步结果或并行操作冲突的交互设计时使用；原生笔迹实现需 pencilkit-engineering。"
---

# 交互与状态

先读 [产品原则](../../../PRODUCT_PRINCIPLES.md)、[设计取舍](../../../docs/product/DESIGN_DECISIONS.md)和[模块边界](../../../docs/module-boundaries.md)。

- 写出状态、触发事件、唯一拥有者、接受条件、拒绝/取消、下一状态及焦点反馈。至少考虑未选/已选、纸面/对象、笔/手指/键盘、草稿/保存中/失败、窗口和账号变化。不要只按视图显隐判定成功。
- 手势冲突中限定对象、事件与事务；落笔、缩放、点击对象、移动、遮挡、键盘及撤销各自检查当前拥有权。保护同笔记 ID、导入一次事务、撤销顺序与权限。异步结果复核身份，不影响新编辑器；不引入任意延时或放宽断言来掩盖竞争。
- 设计默认、异常、恢复和可访问替代；真实输入验证前后及持久结果。改输入/触笔读 [pencilkit-engineering](../pencilkit-engineering/SKILL.md)，改写入读 [note-data-integrity](../note-data-integrity/SKILL.md)。
- 交付状态转换表、关键不变量、最小变更和已验证场景。真实硬件受限时记录未测，不把模拟器当掌触或高刷实证。

所有测试和发布仍走现有授权。
