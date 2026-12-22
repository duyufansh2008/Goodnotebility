# 本机搜索

`DeskSearch.swift` 持有一次搜索的查询、返回位置和待跳转目标，`SearchView.swift` 管结果。关闭搜索后再交给编辑器导航，跳转前复核笔记和对象。不要按同名标题跨工作区复用结果。

`SearchIndex.swift` 消费已保存的变更，`SearchStore.swift` 存放可重建的索引。内容提取见 `SearchContent.swift`，匹配和命中位置见 `SearchMatching.swift` 与 `SearchResults.swift`。手写分组在 `SearchInkLines.swift`，资源控制在 `SearchResources.swift`，保留索引在当前工作区内的提交权。文字识别与语义查找在本机执行，模型由 `OCRManagedPacks.swift` 等入口按授权取得。索引清退、账户切换和系统公开内容分别核验权限。不得把笔迹或全文上传用于检索。

检查 SearchTests、NativeServicesTests、HomeTests。涉及模型来源或识别实现时，按测试指南另做已授权的联网验证。
