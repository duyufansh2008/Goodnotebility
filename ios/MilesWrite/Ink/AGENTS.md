# 工具与笔迹模型

`Instrument.swift` 和 `BrushPalette.swift` 管工具与偏好，`PencilTrace.swift` 记录原生采样，`InkModel.swift` 和 `InkTiles.swift` 处理笔形与局部渲染。实际书写和原生历史仍归画布。不要在每个采样点创建异步任务或复制整幅图。

`WebInk.swift` 处理兼容表示。修改笔形时同时核对预览、重开、缩放、网页交换和 PDF 导出。保留旧笔迹的记录颜色。样例来源见[兼容规则](../../../docs/compatibility.md)。

检查 InkModelTests、WebInkTests、PencilTests 和 WritingTests。压感、悬停、手掌接触和高刷新率表现用真机评估。
