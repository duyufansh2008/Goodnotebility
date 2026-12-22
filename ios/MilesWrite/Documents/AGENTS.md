# 导入、阅读、导出与分享

`FilePanel.swift` 打开操作，`DeskPickers.swift` 接收系统回调。`DeskImport.swift` 按选择票据核对目标并等选择器关闭，`DocsImport.swift` 校验输入，编辑器决定插入对象、分页或恢复。不要把外部 JSON 自动视为备份。取消后由原任务清理自己的副本。

`DocsReader.swift` 持有阅读界面，批注须按原来源、页面和版本交回画布。`DeskPDFExport.swift` 持有进度与取消任务，`DocsRender.swift` 负责渲染。`DeskSharing.swift` 按独立会话移交文件。系统分享未完成时不能提前删除目录，迟到的回调不能影响新会话。

检查 DocsTests、InteropTests、DeskLifetimeTests、WritingTests。重点复核跨笔记切换、损坏输入、PDF 批注、整本取消、共享面板退出和权限失败。
