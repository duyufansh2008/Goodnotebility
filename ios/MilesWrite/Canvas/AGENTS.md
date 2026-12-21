# 画布

从 `CanvasController.swift` 的打开世代、只读投影和对象变更进入。控制器在主线程持有一份可编辑状态，外层只调用命令和读取已发布结果。每个控制器独占以下会话。

| 修改点 | 入口与边界 |
| --- | --- |
| 笔迹与手势 | `CanvasInkInput.swift` 处理原生回调和外观映射，`CanvasGestures.swift` 区分对象移动和原生输入，`CanvasViewport.swift` 变换世界坐标。采样期间不复制整幅笔迹、发观察通知或启动任务。 |
| 选取和撤销 | `CanvasLasso.swift` 和 `CanvasEditing.swift` 先验证对象、笔迹槽和分页，再由 `publishNotebookEdit` 同步提交一次。单独写入笔迹和纸纹时由控制器私有的 `commitInk` 和 `setSheets` 保管撤销前值。撤销与重做见 `CanvasHistory.swift`。文本输入见 `CanvasTextEditing.swift`，先结算草稿再按 ID 重读对象。 |
| 文档与分页 | `CanvasDocuments.swift` 计算文档布局，`CanvasReader.swift` 核对来源及修订，`CanvasPages.swift` 管理分页边界。切换隐藏页不得复用错误的原生撤销栈。 |
| 呈现与写入 | `CanvasRendering.swift` 复用可见图层和 PDF 页面。`CanvasSaving.swift` 在同一串行队列核对文件回执，保留检查点和失败重试。不得跳过 BoardStore 冲突检查，保存成功后才能消费持久化变更。 |

重点检查 PencilTests、BoardTests、DocsTests 和 WritingTests。更改打开、保存、历史或输入生命周期时独立完整验证。压感、误触、延迟、高刷和功耗另用真机核验。
