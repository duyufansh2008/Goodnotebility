# Goodnotebility 项目 Skill 使用指南

本仓库的 Skill 与代码一起演进，适用于单个或多个开发/审查 Agent，不依赖固定模型、席位数量或额外服务。唯一正文位于 `.agents/skills/<name>/SKILL.md`，使用兼容 Agent Skills 的 `name`、`description` 与 Markdown 指令。不要复制到不同工具的目录后分别维护，也不要默认安装第三方 Skill 或运行它的脚本。

## 新 Agent 如何接入

- 开工先读最新 main 的 [开发入口](../AGENTS.md)、[Mac 调度说明](macos-runner.md)与涉及目录的局部 AGENTS.md，再从下表选择与实际用户目标、风险匹配的 Skill。
- 支持项目 Skill 自动发现的工具从 `.agents/skills/` 读取元数据并按任务加载；验证是否已加载，不因目录存在或工具声称支持就假定生效。未自动发现时直接读取本表所链接的 SKILL.md，跟随其中与本次任务相关的引用即可，不需安装工具、联网或改变个人配置。
- Claude Code 与 Gemini CLI 的根入口只引用 AGENTS.md；如果导入功能不可用，请显式读取 AGENTS.md。其他 Agent 可用同一条初始化指令：`先读仓库最新 main 的 AGENTS.md 和 docs/agent-skills.md；依任务选读对应 .agents/skills 的 SKILL.md，并遵守当前目录约定。`
- 先选一个主 Skill，根据跨域风险补充必要的 Skill；无需全量阅读十四份内容。现有产品规则、兼容、隐私、测试与合并门禁优先，Skill 不改变权限或允许额外远端执行。

## 按任务选择

| 任务 | 优先读取 | 何时补充 |
| --- | --- | --- |
| 笔迹、套索、PencilKit、缩放误触、压感 | [pencilkit-engineering](../.agents/skills/pencilkit-engineering/SKILL.md) | 状态归属用 interaction-design；保存边界用 note-data-integrity |
| 自动保存、旧档、恢复、同步、账户、PDF/AI 写回及授权 | [note-data-integrity](../.agents/skills/note-data-integrity/SKILL.md) | 默认动作和确认用 smart-defaults；保持独立验证 |
| 新功能、学生任务路径和 iPad 原生界面 | [ipados-product-design](../.agents/skills/ipados-product-design/SKILL.md) | 按下方产品子域按需读取 |
| 卡顿、掉帧、内存、发热、耗电和启动 | [ipad-performance-energy](../.agents/skills/ipad-performance-energy/SKILL.md) | 触笔用 pencilkit-engineering；写入用 note-data-integrity |
| GitHub Actions、检查失败、PR 交接与合并 | [goodnotebility-ci-engineering](../.agents/skills/goodnotebility-ci-engineering/SKILL.md) | 每次核对最新 Mac 规则及队列 |
| 技术独立审查、新功能与修复的回归证据 | [independent-quality-review](../.agents/skills/independent-quality-review/SKILL.md) | 用户路径体验另用 design-qa |
| 体验审计、待办探索、真实路径调查 | [ux-audit](../.agents/skills/ux-audit/SKILL.md) | 比较路径用 cognitive-load |
| 原生导航、系统控件、窗口、VoiceOver | [apple-hig](../.agents/skills/apple-hig/SKILL.md) | 真机体验由 design-qa 验收 |
| 状态、手势、输入、焦点、撤销 | [interaction-design](../.agents/skills/interaction-design/SKILL.md) | 原生笔迹实现用 pencilkit-engineering |
| 默认动作、AI 建议、异常回退与必要确认 | [smart-defaults](../.agents/skills/smart-defaults/SKILL.md) | 数据/外发边界用 note-data-integrity |
| 量化操作、决策、认知及阻断负担 | [cognitive-load](../.agents/skills/cognitive-load/SKILL.md) | 真实体验验收用 design-qa |
| 折叠进阶设置、低频菜单 | [progressive-disclosure](../.agents/skills/progressive-disclosure/SKILL.md) | 简化范围比较用 cognitive-load |
| 入口、书架、设置分类、术语与导航层级 | [information-architecture](../.agents/skills/information-architecture/SKILL.md) | 进阶设置用 progressive-disclosure |
| 独立产品验收、走通任务至持久/可用结果 | [design-qa](../.agents/skills/design-qa/SKILL.md) | 技术质量与 CI 证据另用 independent-quality-review |

## 典型调用

- “双指缩放时误选图片”：pencilkit-engineering → interaction-design → 独立评审/真实输入验收。查实际手势所有权，不将问题改成延迟保存。
- “断网备份后重新登录出现旧笔记”：note-data-integrity → goodnotebility-ci-engineering → independent-quality-review。固定工作区、修订和回执，不覆盖旧档。
- “首页加课程分类，尽量少操作”：ipados-product-design → information-architecture；必要时 cognitive-load；完成后 design-qa。避免整页翻新。
- “连续书写半小时耗电高”：ipad-performance-energy → pencilkit-engineering；若找到保存问题补 note-data-integrity。提供同设备测量方案而不是估计节电百分比。
- “PR 显示 plan 绿色但 simulator 跳过”：goodnotebility-ci-engineering。确认是否计划内跳过、仍需批次回归及实际证明；不触发重复检查。

## 维护方法

Skill 以简短触发描述、任务入口、不可破坏的不变量、最小实施流程及交付证据为核心。把变化频繁的规则指向当前仓库文档，不复制 CI 配置、测试清单和历史结论。变更 Skill 时核对目录名和 frontmatter 名一致、链接存在、触发不重叠、真实示例选用正确；原名称尽量兼容，新增/改名同步更新本索引。只更新说明不需要模拟器。改动对外发/数据安全/测试规则的约束需同步审查相关文档；不能通过 Skill 取得额外权限。

PR 交付可在现有六项说明中按需列出用过的 Skill、验证范围和未完成验收；不用为此新增每次必填的长报告。独立验收条件以 [体验待办](product/UX_BACKLOG.md) 和仓库规则为准。
