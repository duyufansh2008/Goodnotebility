# 固定基线的 iPad 体验审计

> 历史资料。2026-12-24 已核对下方基线。这里保留当时的任务路径与设计取舍，当前实现及验收进度见[实施状态总表](../audit/2026-12-23-2e6f564/14-IMPLEMENTATION-STATUS.md)。

体验审计固定基线：`5e174dbc4a002be51cfa41d3926bac86eb4c3350`。数字为冻结源码下限或标明的候选估算，不是实测。

## 一、建议先做什么
先让学生明确“我正在干什么、资料是不是安全、出问题还能不能找回来”，再考虑新功能或重构。保留现有原生 PencilKit、直接新建、本地使用不强制登录、原件/批注不同分享范围、受权限限制的 AI 与恢复为副本。

| 顺序 | 改动 | 理由 |
|---|---|---|
| 第一批 / P0 | F01 助教预告和实际发送同源 | 即使用户过去授权了较广范围，本次显示「仅文字」也不能暗中扩大。先用合成 mock 验证，不宣称发生过真实泄露。 |
| 第一批 / P1 | F02、F04、F05 导入、保存和录音失败的安全恢复 | 减少用户整条路径重来、不丢工作；权限和原件不让步。 |
| 第二批 / P1 | F03、F07、F08、F09 PDF 正常放置、页操作、双入口文字、可访问参考 | 集中修同一目标的重复控制与不一致；保留原放置与原生输入。 |
| 须真机拆类型 / P1 | F06 纸面和对象的两指操作 | 图片本来已有保护。用真机看文本/附件，不统一改动所有对象。 |
| 随后 / P2 | F10–F18、F20–F23 | 改发现、术语、恢复入口、状态，先不全局重做设置/工具栏。 |
| 暂缓 / P3 | F19、F24 Spotlight 锚点、历史空间 | 系统来源、真机测量和恢复压力未核，不做全局架构替换。 |

不以“整洁”为由删除用户真实功能。未经允许，不更改备份或外发范围，不外发画布、附件、对话或语音，不改接收方。PDF 权限、原件身份、撤销、切换工作区、键盘/鼠标、Apple Pencil 输入和既有动效是保留线。

## 四、24 项改进：完整验收卡
### F01 · 在助教明确看见「仅文字」后发送 · 保护红线
1. **场景与目标：** 在助教明确看见「仅文字」后发送
2. **固定源码：** [AssistantPanel.swift 1034-1050](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Assistant/AssistantPanel.swift#L1034-L1050) · [AssistantPanel.swift 1102-1114](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Assistant/AssistantPanel.swift#L1102-L1114) · [AssistantPanel.swift 1328-1337](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Assistant/AssistantPanel.swift#L1328-L1337) · [AssistantPanel.swift 1621-1625](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Assistant/AssistantPanel.swift#L1621-L1625) · [AssistantPanel.swift 1689-1704](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Assistant/AssistantPanel.swift#L1689-L1704)
3. **现有路径：** 自定义模型用户过去已有范围许可，待确认修改同时输入可识别公开问句；预告判断没有 edit 门槛，发送判断有，普通分支可准备图、历史或资料。即使现有同意通过，本次预告仍可能不符。
4. **问题与归因：** 显示判断和发送判断源于两套状态门槛，前台本次说明不构成单一执行约束。
5. **提出的路径：** 合并为一个基于会话快照的不可变本次请求计划，预告和实际发送共用。范围变化默认停止，用准确说明让用户选择，或保持原纯文字路线。
6. **动作/决定/术语/弹层：** 普通发送不增加 A；范围变宽新增明确 1D/最多1A。不得把新增的保护算摩擦失败。
7. **影响、风险与验收：** P0；不替换认证/授权，不假称已外泄；不自动扩大范围或换接收方。用合成题、mock 捕获请求字段，覆盖挂着编辑建议、撤回许可、换端点、原文许可与本机/云。
8. **证据与未知：** E0 固定源码，目标为设计估算，尚无当轮 E1/E2；任何特殊输入、风险边界未检查时不算通过。

### F02 · 按页导入受忙状态阻塞→不用重选全套文件 · P1
1. **场景与目标：** 按页导入受忙状态阻塞→不用重选全套文件
2. **固定源码：** [DeskActions.swift 468-484](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Canvas/DeskActions.swift#L468-L484) · [DeskActions.swift 574-575](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Canvas/DeskActions.swift#L574-L575) · [CanvasController.swift 2888-2891](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Canvas/CanvasController.swift#L2888-L2891) · [MilesWriteApp.swift 525-530](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/App/MilesWriteApp.swift#L525-L530)
3. **现有路径：** 选文件和插入，调用先清 offer；当前墨迹/版本不接受，提示用户重新选原件，任务状态丢了。
4. **问题与归因：** 插页被拒绝之前清理有效临时选择，恢复成本被推回系统。
5. **提出的路径：** 在原本/空间/世代和有效期内保留一个受大小约束的入站预览，显示可读原因和一键重试；离开、取消、被新操作替换立即清掉。
6. **动作/决定/术语/弹层：** 从错误提示到看到插入的新页：好／文件／导入／原 PDF／确认拆页 = 5A/1D；App 错误框和再次格式选择各 1，系统文件器另 1。目标从同一故障起状态下重试一次 A1/D0，0 个阻塞弹窗（候选估算）。终点若仅重开选择则旧 4A，未达完成。
7. **影响、风险与验收：** P1；保全上一笔，禁止重复插入，保持原件权限、原字节、取消、切本防串。模拟器 Files、真机提供器尚缺。
8. **证据与未知：** E0 固定源码，目标为设计估算，尚无当轮 E1/E2；任何特殊输入、风险边界未检查时不算通过。

### F03 · 把普通多页 PDF 作为整份夹进指定笔记 · P1
1. **场景与目标：** 把普通多页 PDF 作为整份夹进指定笔记
2. **固定源码：** [MilesWriteApp.swift 492-510](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/App/MilesWriteApp.swift#L492-L510) · [DeskActions.swift 428-465](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Canvas/DeskActions.swift#L428-L465) · [DeskControls.swift 526-543](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Canvas/DeskControls.swift#L526-L543)
3. **现有路径：** 选择「保留整份」只设 staged；随后还要「放在这里」。它并没承诺已放，但同一默认位置的用户要确认两次。
4. **问题与归因：** 选择格式和确认同一默认放置分开放，精确位置本来才有独立决定。
5. **提出的路径：** 只承诺两种清楚行为：「保留整份并插入」带当前本/页数/可撤销；「按页写」仅许可时显示。需要精确位置另保留放置预览/取消，不自动猜。
6. **动作/决定/术语/弹层：** 普通指定文件，默认放置 A5/D1/M-app1+系统文件器1 → A4/D1/M-app1+系统文件器1；精确定位不缩步；单页旧3A不回退。
7. **影响、风险与验收：** P1；不把受限加密文档拆页，不改变页局部坐标/原文件/既有 undo。真正系统 Files/相机未观察。
8. **证据与未知：** E0 固定源码，目标为设计估算，尚无当轮 E1/E2；任何特殊输入、风险边界未检查时不算通过。

### F04 · 保存失败→保住改动并知道下一步 · P1
1. **场景与目标：** 保存失败→保住改动并知道下一步
2. **固定源码：** [DeskActions.swift 39-57](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Canvas/DeskActions.swift#L39-L57) · [CanvasController.swift 2378-2388](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Canvas/CanvasController.swift#L2378-L2388) · [CanvasController.swift 2485-2549](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Canvas/CanvasController.swift#L2485-L2549)
3. **现有路径：** 不同故障共用「检查容量」警示；当前 app 保留内存不能证明强退也能找回，新手可能顺手离开或反复重试。
4. **问题与归因：** 错误映射过于宽泛，无法指导保留已有工作，不能从持久化开始状态推断已写。
5. **提出的路径：** 空间不足／权限与磁盘位置／并发冲突三种人话反馈，保留当前编辑状态，选择安全本机副本或对照原件；阻止既有不安全离开。
6. **动作/决定/术语/弹层：** 不主张删安全确认；无具体可用设备数据，不报数字；目标是故障时下一步一次可见，不让失败显示已保存。
7. **影响、风险与验收：** P1；保原件、同一书/工作区、CAS、复开与旧格式；要测满盘/只读/竞态/杀进程恢复。
8. **证据与未知：** E0 固定源码，目标为设计估算，尚无当轮 E1/E2；任何特殊输入、风险边界未检查时不算通过。

### F05 · 录音继续时仅查看本笔记的题目或资料 · P1
1. **场景与目标：** 录音继续时仅查看本笔记的题目或资料
2. **固定源码：** [FilePanel.swift 125-129](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Documents/FilePanel.swift#L125-L129) · [DeskActions.swift 43-57](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Canvas/DeskActions.swift#L43-L57) · [DeskControls.swift 376-390](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Canvas/DeskControls.swift#L376-L390) · [RecordingSession.swift 419-455](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Storage/RecordingSession.swift#L419-L455) · [DeskPanels.swift 158-179](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Canvas/DeskPanels.swift#L158-L179) · [MilesWriteApp.swift 645-655](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/App/MilesWriteApp.swift#L645-L655) · [DeskControls.swift 432-438](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Canvas/DeskControls.swift#L432-L438)
3. **现有路径：** 题目本入口会为离开作保存，公共路径先停止录音；用户目标是查看而不是结束，本机失败也不能继续该段。
4. **问题与归因：** 同本读与离开复用公共函数，录音生命周期停止发生在保存前。
5. **提出的路径：** 只在同一本、当前前台场景的临时只读预览允许不停录音；返回搜索结果的实际打开也须区分同本/跨本。全屏题目本可能影响生命周期，在验证前不承诺继续，可用非模态预览或明确结束再开。切本/锁/回书架保留现有安全策略。
6. **动作/决定/术语/弹层：** 打开题目本保持 A2；改善不是少按而是避免误停、重启与录音断段。
7. **影响、风险与验收：** P1；不能隐瞒录音、延迟权限或绕后台/隐私，录音中断、来电、锁屏、录音空间和真实关闭都要验。
8. **证据与未知：** E0 固定源码，目标为设计估算，尚无当轮 E1/E2；任何特殊输入、风险边界未检查时不算通过。

### F06 · 未选对象时双指缩放纸面；明确选中才调整对象 · P1
1. **场景与目标：** 未选对象时双指缩放纸面；明确选中才调整对象
2. **固定源码：** [CanvasController.swift 928-995](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Canvas/CanvasController.swift#L928-L995) · [CanvasController.swift 1901-1939](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Canvas/CanvasController.swift#L1901-L1939) · [DeskControls.swift 731-737](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Canvas/DeskControls.swift#L731-L737)
3. **现有路径：** 图片已进选择门槛；其它非连续对象仍可能接管捏合并选中对象，同一两指在笔迹区和对象区结果不同。
4. **问题与归因：** 手势在纸面和对象的路由与对象类型、工具状态隐式耦合。
5. **提出的路径：** 补清纸面／对象所有权和非手势替代。现已保护图片，不回改。对文本/非连续文档等先逐类型在复测观察，若未选对象抢占缩放，则默认纸面，明确对象编辑才缩放/转动，不能对所有类型一刀切。
6. **动作/决定/术语/弹层：** 纸面 1A→1A，消掉隐式决策；旧直接捏未选择对象 A1→明确选择后 A2–3，是有意取舍，须实测而非只报收益。
7. **影响、风险与验收：** P1；守现有图片、连续 PDF、不双重放大、指尖先后、多窗/缩放/压感/Pencil手势零回退。
8. **证据与未知：** E0 固定源码，目标为设计估算，尚无当轮 E1/E2；任何特殊输入、风险边界未检查时不算通过。

### F07 · 以相同方式插页或翻页，并保住已写页 · P1
1. **场景与目标：** 以相同方式插页或翻页，并保住已写页
2. **固定源码：** [NoteControls.swift 48-55](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Canvas/NoteControls.swift#L48-L55) · [NoteControls.swift 178-181](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Canvas/NoteControls.swift#L178-L181) · [NoteControls.swift 260-265](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Canvas/NoteControls.swift#L260-L265) · [CanvasController.swift 2809-2814](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Canvas/CanvasController.swift#L2809-L2814) · [CanvasController.swift 2908-2924](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Canvas/CanvasController.swift#L2908-L2924)
3. **现有路径：** 两个「空白页」入口一个用空样式，一个继承上页；目录可能响应 tap 就关，即使 controller 拒绝当前页变动。
4. **问题与归因：** 操作同名但默认构造不同，展示收起也未等待事务被接受。
5. **提出的路径：** 稳定目录入口，明确「续写一页」（继承当前纸型）和按需「新纸型」；状态拒绝保留目录/可恢复反馈，不排队过期页 id。
6. **动作/决定/术语/弹层：** 目录内继续保持固定 A2；只读新用户与主动选真正空白纸另算；改善可预测性不求减操作。
7. **影响、风险与验收：** P1；保持真实页 ID、原布局、缩略页、第一至末页、虚拟预留页和 undo；真机/长笔记待验。
8. **证据与未知：** E0 固定源码，目标为设计估算，尚无当轮 E1/E2；任何特殊输入、风险边界未检查时不算通过。

### F08 · 在画布写文字，不进两套编辑器 · P1
1. **场景与目标：** 在画布写文字，不进两套编辑器
2. **固定源码：** [DeskControls.swift 432-458](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Canvas/DeskControls.swift#L432-L458) · [FilePanel.swift 205-225](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Documents/FilePanel.swift#L205-L225) · [DeskActions.swift 214-222](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Canvas/DeskActions.swift#L214-L222) · [DeskPanels.swift 57-75](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Canvas/DeskPanels.swift#L57-L75) · [CanvasController.swift 3032-3063](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Canvas/CanvasController.swift#L3032-L3063)
3. **现有路径：** 工具栏是在纸上写；菜单「添加文字」走独立 BlockEditor 的输入/完成，焦点和撤销语义不一。
4. **问题与归因：** 两个入口各用不同编辑器，会话/焦点/退出不同。
5. **提出的路径：** 保留可发现两入口，都用现有画布文字编辑；无法安全定位时请用户点位置，不覆盖已有文本。
6. **动作/决定/术语/弹层：** 工具原 A3/M0；菜单副路切换笔记本→更多操作→添加文字→输入→完成 A5/M-app1；内联安全自动定位目标 A4/M0，否则手点位置仍 A5/M0。
7. **影响、风险与验收：** P1；复用已修焦点，检查 Command、Scribble、IME、选区、浮键盘/聚焦切换、不产生空对象。历史同 SHA stock 真成功不替代本路线。
8. **证据与未知：** E0 固定源码，目标为设计估算，尚无当轮 E1/E2；任何特殊输入、风险边界未检查时不算通过。

### F09 · 用 VoiceOver 读同一篇讲义并同时写 · P1
1. **场景与目标：** 用 VoiceOver 读同一篇讲义并同时写
2. **固定源码：** [HomeView.swift 932-941](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/App/HomeView.swift#L932-L941) · [NotebookReference.swift 242-261](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/App/NotebookReference.swift#L242-L261) · [NotebookReference.swift 398-420](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/App/NotebookReference.swift#L398-L420)
3. **现有路径：** 进入只读对照可翻页、图像被读为「只读快照」，但正文未作为文本/文档提供。可达到第 2 页却达不到读第 2 页内容。
4. **问题与归因：** 可访问的导航不等于可访问正文；图像快照只有通用标签。
5. **提出的路径：** 在确有可读语义、权限允许时复用现有可访问阅读器或明确当前页可读按钮；图像只提供可找原文件的替代。
6. **动作/决定/术语/弹层：** 旧目标未完成，不虚造 A；目标最多一次从参考窗口进入该页的可访问读法，不等于 OCR 默认开启。
7. **影响、风险与验收：** P1；不得提取受限内容或成为第二个 writer；同窗口同步、长页、VO/键盘、设备资源等待独立实测。
8. **证据与未知：** E0 固定源码，目标为设计估算，尚无当轮 E1/E2；任何特殊输入、风险边界未检查时不算通过。

### F10 · 误把笔记移出书架→找回同一本 · P2
1. **场景与目标：** 误把笔记移出书架→找回同一本
2. **固定源码：** [HomeView.swift 763-771](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/App/HomeView.swift#L763-L771) · [HomeView.swift 954-963](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/App/HomeView.swift#L954-L963) · [SettingsScreen.swift 481-524](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Settings/SettingsScreen.swift#L481-L524) · [BoardStore.swift 1025-1031](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Storage/BoardStore.swift#L1025-L1031)
3. **现有路径：** 界面叫删除但处理为可恢复移除；恢复藏在设置画板。提示知道去哪儿仍要离开原书架找。
4. **问题与归因：** 用户任务与设置位置和「删除」命名不一致，且要求返回到书架。
5. **提出的路径：** 沿书架出现可访问『撤销』，加一个可长期找到的「最近移除」；命名改为移出书架，不推成云端也被删。
6. **动作/决定/术语/弹层：** 同起点已误移除、同终点原卡恢复仍在书架：4A（设置、画板、恢复、关闭，滚动另计）→1A即时 / 2A事后，旧4A包含回书架。
7. **影响、风险与验收：** P2；保留安全确认和账号隔离，Undo 显示时限外仍可恢复；锁/切空间时无跨环境受理；VoiceOver提示并不抢夺原焦点。
8. **证据与未知：** E0 固定源码，目标为设计估算，尚无当轮 E1/E2；任何特殊输入、风险边界未检查时不算通过。

### F11 · 助教找到该做的事，不必读完“更多” · P2
1. **场景与目标：** 助教找到该做的事，不必读完“更多”
2. **固定源码：** [AssistantPanel.swift 584-616](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Assistant/AssistantPanel.swift#L584-L616) · [AssistantPanel.swift 660-692](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Assistant/AssistantPanel.swift#L660-L692) · [AssistantPanel.swift 1068-1118](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Assistant/AssistantPanel.swift#L1068-L1118)
3. **现有路径：** 同一个 44pt 助教更多混杂设置、本次资料、联网、历史、练习、资料、导出/记忆等；常态 10 顶层项，满足条件最多13，且偏好和资料同图标。
4. **问题与归因：** 以功能集合组织而不是当前工作；图标重复削弱理解。
5. **提出的路径：** 发问本次范围和接收者就地；会话菜单只含会话；由统一学习入口展示练习/本机工具；高级配置降层，保留原命令而非删。
6. **动作/决定/术语/弹层：** 例：本机摘录起点画板、终点工具打开，A3 仍A3；下降的是必须扫描的跨类别项目和概念，不把同 menu 层隐藏算作减少。
7. **影响、风险与验收：** P2；并发私隐 F01 先做；不自动开云/记忆；保留独立测试题本和本机写回。
8. **证据与未知：** E0 固定源码，目标为设计估算，尚无当轮 E1/E2；任何特殊输入、风险边界未检查时不算通过。

### F12 · 知道设置自定义 AI 是否可回答、是否能联网 · P2
1. **场景与目标：** 知道设置自定义 AI 是否可回答、是否能联网
2. **固定源码：** [SettingsScreen.swift 7-8](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Settings/SettingsScreen.swift#L7-L8) · [SettingsScreen.swift 461-474](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Settings/SettingsScreen.swift#L461-L474) · [TutorModelSettings.swift 103-134](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Assistant/TutorModelSettings.swift#L103-L134) · [TutorModelSettings.swift 246-286](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Assistant/TutorModelSettings.swift#L246-L286) · [TutorModelSettings.swift 377-472](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Assistant/TutorModelSettings.swift#L377-L472) · [TutorModelSettings.swift 506-508](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Assistant/TutorModelSettings.swift#L506-L508)
3. **现有路径：** 新端点要获取模型列表，失败没手工模型ID给首次配置者；文本能回答与实际 Web 能力测试不同，但在同一设置容易读成一个成功。自定义接口仍是高级偏好。
4. **问题与归因：** 把连接、模型列表、答案、网页功能与同意都装在一个工程表单里。
5. **提出的路径：** 学生语言『能回答／已核验可查网页』，可在高级中手填 ID 并以合成题真实验证。公共检索/原问句/私有资料分开，不设计默认外发。
6. **动作/决定/术语/弹层：** 首次多模型并开启搜索同起点明确 9A（回助教 +1），目标约 8A（回去仍计）；预设问答依旧3。确认/授权和成本独立实测。
7. **影响、风险与验收：** P2；不上真实 key/题目，不因无 Web 阻塞文字回答，失败时仍能抄保存旧配置；简/繁/英标签核对。
8. **证据与未知：** E0 固定源码，目标为设计估算，尚无当轮 E1/E2；任何特殊输入、风险边界未检查时不算通过。

### F13 · 找回关键词，真无结果和仍在索引不同 · P2
1. **场景与目标：** 找回关键词，真无结果和仍在索引不同
2. **固定源码：** [SearchView.swift 103-174](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Search/SearchView.swift#L103-L174) · [SearchView.swift 312-384](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Search/SearchView.swift#L312-L384) · [DeskActions.swift 165-188](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Canvas/DeskActions.swift#L165-L188)
3. **现有路径：** pending 时现在不会误显示无结果（原假设撤回）；部分结果可用、OCR未完、失败回退混列须认真读通用小字。
4. **问题与归因：** 结果缺失的机制不同，但用户状态表达未充分区分。
5. **提出的路径：** 以『已查到』『还在识别』『部分没找到可重试』贴近结果，保留『当前范围』，切类别/返回记住原锚点。 当图片来源被选但图片识别关闭（即使手写开）时，说明当前未查照片/扫描件，提供显式本机开启，不自动下载。
6. **动作/决定/术语/弹层：** 书架→输入→打开匹配 3A（焦点另计）→保持3A；不悄悄扩到整个工作区。
7. **影响、风险与验收：** P2；本机索引/隐私、扫描耗电、英中混合内容没有量测。
8. **证据与未知：** E0 固定源码，目标为设计估算，尚无当轮 E1/E2；任何特殊输入、风险边界未检查时不算通过。

### F14 · 按自己的目标交作业或备份可编辑数据 · P2
1. **场景与目标：** 按自己的目标交作业或备份可编辑数据
2. **固定源码：** [FilePanel.swift 96-106](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Documents/FilePanel.swift#L96-L106) · [FilePanel.swift 168-199](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Documents/FilePanel.swift#L168-L199) · [FilePanel.swift 205-255](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Documents/FilePanel.swift#L205-L255) · [MilesWriteApp.swift 511-515](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/App/MilesWriteApp.swift#L511-L515)
3. **现有路径：** 文件面板既有整本入口、更多中又有同整本操作；单份讲义、批注、原件、备份、课堂录音是不同内容/收件方。重复不应该成为默认询问理由。
4. **问题与归因：** 同一个导出菜单同时表达内容范围、受众和恢复格式。
5. **提出的路径：** 按『分享给别人』『保留可编辑副本』并给范围说明；整本分享不加鼠标点击；保留明确一次警告含语音的导出。
6. **动作/决定/术语/弹层：** 典型整本: 文件→整本→系统目的地，3A起→3A起，不含系统后续，保留目的地确认。
7. **影响、风险与验收：** P2；覆盖原件字节、越权注释、分页内容层/整个无限画布有意识的范围、录音不静默发送。
8. **证据与未知：** E0 固定源码，目标为设计估算，尚无当轮 E1/E2；任何特殊输入、风险边界未检查时不算通过。

### F15 · iCloud 恢复列表断网后能原位刷新 · P2
1. **场景与目标：** iCloud 恢复列表断网后能原位刷新
2. **固定源码：** [ICloudBackupPanel.swift 114-170](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Sync/ICloudBackupPanel.swift#L114-L170) · [CloudPanel.swift 39-53](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Sync/CloudPanel.swift#L39-L53)
3. **现有路径：** 云历史 sheet 首进加载，失败只有文字，无就地重试。若用户还想恢复，要退出再进，读不清缓存是否当前。
4. **问题与归因：** 恢复 sheet 并无正确的原位再读取分支。
5. **提出的路径：** 加清楚『重新读取备份』与缓存时间/未核验状态；恢复始终新副本，未授权停止。
6. **动作/决定/术语/弹层：** 断网失败后：收起并重进 2A → 原位重试 1A，不去掉账号/同意保护。
7. **影响、风险与验收：** P2；真 iCloud 账户、网络切换/重鉴权、CAS 预算、锁状态以及同用户隔离待验证。
8. **证据与未知：** E0 固定源码，目标为设计估算，尚无当轮 E1/E2；任何特殊输入、风险边界未检查时不算通过。

### F16 · 设置只露出当下要调的事，不重做所有设置 · P2
1. **场景与目标：** 设置只露出当下要调的事，不重做所有设置
2. **固定源码：** [SettingsScreen.swift 7-33](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Settings/SettingsScreen.swift#L7-L33) · [SettingsScreen.swift 253-317](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Settings/SettingsScreen.swift#L253-L317) · [SettingsScreen.swift 414-474](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Settings/SettingsScreen.swift#L414-L474) · [VersionSettings.swift 230-269](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Settings/VersionSettings.swift#L230-L269)
3. **现有路径：** 顶层8分类但「画板」混纸张以外的系统集成、合并 PDF 文件、AI、列表；性能/P95和远端 PR 对多数学生不构成任务入口。
4. **问题与归因：** 当前设置以实现模块聚合，不总对应用户要完成的事。
5. **提出的路径：** 就地给笔记/书写/搜索等主要设置；保留 iPad 适应性 sidebar，但把技术诊断留高级、更新默认说已装/有无可更新，PR 详情原有继续可开。
6. **动作/决定/术语/弹层：** 不硬降 8 到某数字；同一高频任务使用设置入口正可找到，任务交互不加层。高级维护者仍能到原控件。
7. **影响、风险与验收：** P2；设置值/作用域、原发布缓存与数据请求不变，不用 UI 整体换皮。
8. **证据与未知：** E0 固定源码，目标为设计估算，尚无当轮 E1/E2；任何特殊输入、风险边界未检查时不算通过。

### F17 · 知道撤销有效而不把后来的一步错撤销 · P2
1. **场景与目标：** 知道撤销有效而不把后来的一步错撤销
2. **固定源码：** [DeskControls.swift 993-1000](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Canvas/DeskControls.swift#L993-L1000) · [CanvasController.swift 1599-1628](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Canvas/CanvasController.swift#L1599-L1628)
3. **现有路径：** 按钮看历史可用，但当前墨迹/缩放/录音等让 controller 按策略拒绝；可能显示能用却点不动。
4. **问题与归因：** 可点击状态和真正执行的条件不是一份来源。
5. **提出的路径：** 可用性和原因由同一抑制条件驱动，暂不可用时有可访问说明；稍后手动而非排队到新动作。
6. **动作/决定/术语/弹层：** 可用后仍 1A；不报任意减少，避免无法量度误操作连按。
7. **影响、风险与验收：** P2；Cmd-Z/redo 顺序、IME/原生历史/书写延迟不退，静态不等于真实顺滑。
8. **证据与未知：** E0 固定源码，目标为设计估算，尚无当轮 E1/E2；任何特殊输入、风险边界未检查时不算通过。

### F18 · 首次写笔记，而不是先完成一门教程 · P2
1. **场景与目标：** 首次写笔记，而不是先完成一门教程
2. **固定源码：** [MilesWriteApp.swift 21-32](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/App/MilesWriteApp.swift#L21-L32) · [MilesWriteApp.swift 107-126](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/App/MilesWriteApp.swift#L107-L126) · [SettingsTutorial.swift 146-196](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Settings/SettingsTutorial.swift#L146-L196) · [HomeView.swift 805-821](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/App/HomeView.swift#L805-L821)
3. **现有路径：** 第一次出现覆盖教程。用户只想第一笔也要先跳过；完整动画并不是问题，强占第一件事才是问题。
4. **问题与归因：** 帮助在第一件事之前阻塞，不代表教程内容不值得留。
5. **提出的路径：** 先呈书架与新建，非阻塞指南和明确复看；保留完整五课动画及新手选择，真实性/隐私提示不省掉。
6. **动作/决定/术语/弹层：** 同为安装首次，本机无需登录 iPad Pencil：3A/D1/M-app1 → 2A/D0/M-app0，选择完整教程仍允许。
7. **影响、风险与验收：** P2；天气/账号/云权限提示不自动授权；保留 Reduce Motion、VO顺序、重启见证。
8. **证据与未知：** E0 固定源码，目标为设计估算，尚无当轮 E1/E2；任何特殊输入、风险边界未检查时不算通过。

### F19 · 系统搜索点命中可靠分清打开本和打开页 · P3
1. **场景与目标：** 系统搜索点命中可靠分清打开本和打开页
2. **固定源码：** [StudyAccess.swift 245-264](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/App/StudyAccess.swift#L245-L264) · [StudyAccess.swift 406-410](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/App/StudyAccess.swift#L406-L410) · [StudyAccess.swift 486-489](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/App/StudyAccess.swift#L486-L489) · [DeskActions.swift 165-188](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Canvas/DeskActions.swift#L165-L188)
3. **现有路径：** Spotlight 正文按本聚合，和 App 内可在页内命中不是同一能力；用户期望点结果回对应位置。
4. **问题与归因：** 系统标题/正文聚合没有 App 内的精确页级锚点。
5. **提出的路径：** 只有可验证且授权锚点才跳页，否则明确打开笔记/提供本机定位，不扩大默认索引。
6. **动作/决定/术语/弹层：** 尝试点系统结果 A1→A1；不报搜索综合命中提升。
7. **影响、风险与验收：** P3；撤销正文权限、跨账号旧索引、有权限的真机系统结果与性能待测。
8. **证据与未知：** E0 固定源码，目标为设计估算，尚无当轮 E1/E2；任何特殊输入、风险边界未检查时不算通过。

### F20 · 在学科题目本把常见复习任务快速找出来 · P2
1. **场景与目标：** 在学科题目本把常见复习任务快速找出来
2. **固定源码：** [QuestionBoard.swift 19-33](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Assistant/QuestionBoard.swift#L19-L33) · [QuestionBoard.swift 206-220](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Assistant/QuestionBoard.swift#L206-L220) · [QuestionBoard.swift 310-359](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Assistant/QuestionBoard.swift#L310-L359) · [QuestionBoard.swift 496-519](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Assistant/QuestionBoard.swift#L496-L519)
3. **现有路径：** 12种过滤/状态；「全部」不包括待筛选，某些空态才解释。颜色与图标无实拍，不冒称任务数量常见。
4. **问题与归因：** 多种任务状态在平级过滤，包含关系与语言预期不完全一致。
5. **提出的路径：** 明显列待作答/待复习/待筛选数；其他过滤按需。保持原题往返入口、收录策略和复习状态。
6. **动作/决定/术语/弹层：** 普通收题动作保持原 3A；对特定筛选路线不承诺降触数，先对新手可发现性计正确率。
7. **影响、风险与验收：** P2；原题页定位/锚点、主动收录与自动辅助、同账户和恢复。
8. **证据与未知：** E0 固定源码，目标为设计估算，尚无当轮 E1/E2；任何特殊输入、风险边界未检查时不算通过。

### F21 · 把本机保存、云备份和同步状态说清楚 · P2
1. **场景与目标：** 把本机保存、云备份和同步状态说清楚
2. **固定源码：** [DeskControls.swift 461-489](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Canvas/DeskControls.swift#L461-L489) · [CloudPanel.swift 39-47](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Sync/CloudPanel.swift#L39-L47) · [CloudPanel.swift 183-212](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Sync/CloudPanel.swift#L183-L212) · [ICloudBackupPanel.swift 86-110](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Sync/ICloudBackupPanel.swift#L86-L110) · [FilePanel.swift 195-237](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Documents/FilePanel.swift#L195-L237)
3. **现有路径：** 当前有本地已保存与独立云凭据，但最新备份状态在账户而 Drive 提示进缩放菜单，手动导出亦叫备份，达到三套同词异义。
4. **问题与归因：** 状态跨画布、账户与文件，备份、同步和导出表面相似。
5. **提出的路径：** 状态区独立呈现当前版本已在设备/待同步/本版已获云确认；历史与管理保留账户，绝不根据上次时间推出当前已备份。
6. **动作/决定/术语/弹层：** 已开启者看状态大致 A1→A0（估算）；iCloud/Drive登录授权、覆盖冲突仍按必须决定计。
7. **影响、风险与验收：** P2；不自动打开备份，不扩大同步、不轮询加耗电；真实接收方、版本身份以及设备重开验。
8. **证据与未知：** E0 固定源码，目标为设计估算，尚无当轮 E1/E2；任何特殊输入、风险边界未检查时不算通过。

### F22 · 助教收起后仍可用硬件键盘在当前画布工作 · P2
1. **场景与目标：** 助教收起后仍可用硬件键盘在当前画布工作
2. **固定源码：** [MilesWriteApp.swift 344-348](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/App/MilesWriteApp.swift#L344-L348) · [MilesWriteApp.swift 672-675](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/App/MilesWriteApp.swift#L672-L675) · [DeskControls.swift 347-359](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Canvas/DeskControls.swift#L347-L359) · [StudyAccess.swift 445-467](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/App/StudyAccess.swift#L445-L467)
3. **现有路径：** 折叠之后 tutorVisible 仍真，快捷键与系统切换仍被压住；打开采取全局退键盘，可能影响画布。必须区分有草稿/待确认状态。
4. **问题与归因：** 折叠对象仍被当作显示遮罩，影响快捷键和正常状态恢复。
5. **提出的路径：** 只读 idle 折叠不等于遮罩，恢复当前画布快捷操作；待发送、未保存和锁仍堵，退出只影响助教自己，不能静默给跨本请求许可。
6. **动作/决定/术语/弹层：** 已折叠 idle 的原快捷动作理应还是一次，现可能要多一步关助教；不作真实计数。
7. **影响、风险与验收：** P2；复盘短键误发送、原选择工具、焦点顺序、命令菜单、锁和伴随录音。
8. **证据与未知：** E0 固定源码，目标为设计估算，尚无当轮 E1/E2；任何特殊输入、风险边界未检查时不算通过。

### F23 · 混合使用键盘、Pencil 和 VoiceOver 能对录音操作 · P2
1. **场景与目标：** 混合使用键盘、Pencil 和 VoiceOver 能对录音操作
2. **固定源码：** [RecordingPanel.swift 41-97](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Storage/RecordingPanel.swift#L41-L97) · [RecordingPanel.swift 511-538](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Storage/RecordingPanel.swift#L511-L538) · [CanvasController.swift 1963-1979](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Canvas/CanvasController.swift#L1963-L1979)
3. **现有路径：** 画布胶囊一部分用命中区坐标分发，外观像操作；另有长按与带标签播放器，不应说全不可用。实际 VO 无法完整由源码判断。
4. **问题与归因：** 原生辅助功能实际可达不能由画出的 hit region 推断。
5. **提出的路径：** 录制时露出同位可访问暂停/重点，保留播放器、暂停和保存安全；无新永久栏，提供非手势/非颜色仍可走的目标路径。
6. **动作/决定/术语/弹层：** 原 1A 视觉主路线保持；可访问路线尚无测数。
7. **影响、风险与验收：** P2；真实 TCC/播放中断、调用状态、紧凑窗/动效和键盘不抢焦点。
8. **证据与未知：** E0 固定源码，目标为设计估算，尚无当轮 E1/E2；任何特殊输入、风险边界未检查时不算通过。

### F24 · 安全理解历史版本占空间，不粗暴删恢复点 · P3
1. **场景与目标：** 安全理解历史版本占空间，不粗暴删恢复点
2. **固定源码：** [BoardStore.swift 640-664](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Storage/BoardStore.swift#L640-L664) · [BoardStore.swift 891-975](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Storage/BoardStore.swift#L891-L975) · [CloudPanel.swift 514-535](https://github.com/duyufansh2008/Goodnotebility/blob/5e174dbc4a002be51cfa41d3926bac86eb4c3350/ios/MilesWrite/Sync/CloudPanel.swift#L514-L535)
3. **现有路径：** 自动快照有界但手动与同步冲突历史需保留；界面能见单条大小，不等于全空间或物理用量。当前有没有真实压力未知。
4. **问题与归因：** 人工和冲突的保留目的与自动快照不同，不适合一套隐性自动删除。
5. **提出的路径：** 显示空间估算/分组、手动明示清理、冲突历史保留；不以用户没见过为由变更默认清理。
6. **动作/决定/术语/弹层：** 不报减步；设计目标是能理解备份开销、能复开原本与指定版本。
7. **影响、风险与验收：** P3；老格式、共享文件、APFS 回收/稀疏物理容量必须真测；不可转为难挽回的自动删。
8. **证据与未知：** E0 固定源码，目标为设计估算，尚无当轮 E1/E2；任何特殊输入、风险边界未检查时不算通过。


交叉审查的定稿见 [设计取舍](DESIGN_DECISIONS.md)，优先级与验收见 [实施待办](UX_BACKLOG.md)。截至冻结基线，本轮没有运行 App/截图/真机交互；正文各项是 E0 源码发现。
