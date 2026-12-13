# 按功能定位代码

网页从 `src/main.ts` 挂载，iOS 从 `ios/MilesWrite/MilesWriteApp.swift` 进入。两端各自维护 UI 和本地数据，通过文件、同步协议与工具定义互通。浏览器在本机完成书写、文档解析和搜索。

下表网页路径相对 `src/`，原生路径相对 `ios/MilesWrite/`。按任务读对应行，再查[验证指南](testing.md)。

| 任务 | 网页入口与数据 | 原生入口与数据 |
| --- | --- | --- |
| 首页、登录、个人画板 | `Entrance.svelte`、`Workspace.svelte`、`Library.svelte`、`access.ts` | `HomeView.swift`、`CloudAccount.swift` |
| 笔输入、预测、擦除 | `canvas.ts`、`ink.ts`、`render/` | `CanvasController.swift`、`PencilTrace.swift`、`InkTiles.swift` |
| 选择、移动、撤销 | `App.svelte`、`lasso.ts`、`scene.ts` | `CanvasController.swift`、`BoardBlock.swift` |
| PDF、Office、书籍和媒体 | `FilePanel.svelte`、`documents.ts`、`pdf-import.ts`、`export-documents.ts` | `DocsImport.swift`、`DocsReader.swift`、`DocsRender.swift` |
| 本机保存、文件交换 | `storage.ts`、`personal-store.ts`、`board-file.ts` | `BoardStore.swift`、`WebBoard.swift` |
| Drive 增量与冲突 | `drive-sync.ts`、`Workspace.svelte` | `CloudDrive.swift`、`CloudAccount.swift` |
| 搜索和识别 | `search/search-engine.ts`、`search/search-ocr.ts` | `SearchIndex.swift`、`SearchPaddle.swift` |
| 助教与可编辑对象 | `AssistantPanel.svelte`、`assistant-board.ts`、`assistant-artifacts.ts` | `AssistantPanel.swift`、`AssistantTools.swift` |
| 设置、主题与偏好 | `SettingsBoard.tsx`、`RenderSettings.tsx`、`appearance.css` | `SettingsScreen.swift`、`Settings.xcstrings` |

## 数据流

- 手写输入从实际采样进入预览和场景。提交后更新历史、持久化与同步队列。改变笔形时检查预览、静态图块和 PDF 导出。渲染细节见 [GPU 说明](gpu-rendering.md)。
- 本机存档与 Google Drive 同步分开。登录授权由 `server/google.mjs` 协调，客户端读写 Drive 应用数据。跨端修改先读[兼容规则](compatibility.md)。
- 助教请求进入 `server/assistant.mjs`，服务端校验访问权限和工具输入。客户端展示建议，涉及原件的改动经确认后进入画板历史。具体路由和依赖见[网页指南](web.md)及[原生云服务](ios-cloud.md)。
