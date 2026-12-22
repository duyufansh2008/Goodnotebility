# 按功能定位代码

网页从 `src/main.ts` 挂载，iOS 从 `ios/MilesWrite/App/MilesWriteApp.swift` 进入。两端各自维护 UI 和本地数据，通过文件、同步协议与工具定义互通。浏览器在本机完成书写、文档解析和搜索。

下表网页路径相对 `src/`，原生路径相对 `ios/MilesWrite/`。按任务读对应行，再查[数据所有权与测试索引](module-boundaries.md)和[验证指南](testing.md)。编辑器从 `App/EditorScenes.swift` 按打开令牌创建 `App/WritingDesk.swift`。后台返回的结果由功能自身校验，登出、切换笔记和退出界面时经 `App/DeskLifecycle.swift` 收尾。

| 任务 | 网页入口与数据 | 原生入口与数据 |
| --- | --- | --- |
| 首页、登录、个人画板 | `app/Entrance.svelte`、`app/Workspace.svelte`、`app/Library.svelte`、`app/access.ts` | `App/HomeView.swift`、`App/PersonalShelf.swift`、`Sync/CloudAccount.swift` |
| 笔输入、预测、擦除（Apple 端实时书写与预测由 PencilKit 负责） | `canvas/canvas.ts`、`canvas/navigation.ts`、`ink/ink.ts`、`render/` | `Canvas/CanvasInkInput.swift`、`Ink/PencilTrace.swift`、`Ink/InkTiles.swift` |
| 选择、移动、撤销 | `canvas/App.svelte`、`canvas/history.ts`、`ink/lasso.ts`、`canvas/scene.ts` | `Canvas/CanvasLasso.swift`、`Canvas/CanvasGestures.swift`、`Canvas/CanvasEditing.swift`、`Canvas/CanvasHistory.swift` |
| PDF、Office、书籍和媒体 | `documents/FilePanel.svelte`、`documents/documents.ts`、`documents/pdf-import.ts`、`documents/export-documents.ts` | `Documents/DocsImport.swift`、`Documents/DocsReader.swift`、`Documents/DocsRender.swift`、`Canvas/CanvasPDFPages.swift` |
| 本机保存、文件交换 | `storage/storage.ts`、`storage/personal-store.ts`、`storage/board-file.ts` | `Storage/Library.swift`、`Canvas/CanvasSaving.swift`、`Storage/BoardStore.swift`、`Storage/BoardArchive.swift`、`Storage/WebBoard.swift` |
| Drive 增量与冲突 | `sync/drive-sync.ts`、`app/Workspace.svelte` | `Sync/CloudDrive.swift`、`Sync/CloudCheckpoint.swift`、`Sync/CloudMerge.swift` |
| 打开、导航、翻页与缩放 | `app/Workspace.svelte`、`canvas/navigation.ts` | `Storage/PagedOpening.swift`、`Canvas/DeskNavigation.swift`、`Canvas/CanvasPages.swift`、`Canvas/CanvasViewport.swift` |
| 录音与回听 | `voice/VoicePanel.svelte`、`voice/recording.ts` | `Storage/RecordingSession.swift`、`Storage/RecordingPanel.swift`、`Storage/VoiceFiles.swift` |
| 文件导入、导出、分享和备份 | `documents/FilePanel.svelte`、`documents/export-documents.ts` | `Documents/DeskImport.swift`、`Documents/DeskPDFExport.swift`、`Documents/DeskSharing.swift`、`Sync/DeskBackup.swift` |
| 搜索和识别 | `search/search-engine.ts`、`search/search-ocr.ts` | `Search/SearchIndex.swift`、`Search/SearchPaddle.swift` |
| 助教与可编辑对象 | `assistant/AssistantPanel.svelte`、`assistant/assistant-board.ts`、`assistant/naming.ts`、`../shared/assistant-artifacts.ts` | `Assistant/AssistantPanel.swift`、`Assistant/TutorRequestState.swift`、`Assistant/TutorDelivery.swift`、`Assistant/AssistantTools.swift` |
| 设置、主题与偏好 | `settings/SettingsBoard.tsx`、`settings/RenderSettings.tsx`、`app/appearance.css` | `Settings/SettingsScreen.swift`、`Settings.xcstrings` |

## 原生编辑器

- 工具栏选项在 `Canvas/DeskToolbar.swift`，布局在 `Canvas/DeskLayout.swift`，弹层路由在 `App/DeskPresentation.swift`。临时操作随编辑器关闭而取消。录音回听和题卡跳转须核对笔记、页和工作区。
- 题目本界面在 `Assistant/QuestionBoard.swift`。圈选和已保存的对象增量在 `Assistant/DeskQuestions.swift` 分开管理。已提交的增量由窗口继续处理，只能引用原笔记，不能向新编辑器显示错误。
- 分页读取见 `Storage/PagedOpeningLoader.swift`，恢复与归档见 `Storage/BoardRecovery.swift` 和 `Storage/BoardArchive.swift`。窗口同步入口依次核对 `Sync/DriveSyncScope.swift` 和 `Sync/DriveSyncRecords.swift`。设备验证的工程输入在 `ios/ci/device_inputs.py` 检查。

## 数据流

- 手写输入从实际采样进入预览和场景。提交后更新历史、持久化与同步队列。改变笔形时检查预览、静态图块和 PDF 导出。渲染细节见 [GPU 说明](gpu-rendering.md)。
- 本机存档与 Google Drive 同步分开。登录授权由 `server/google.mjs` 协调，客户端读写 Drive 应用数据。跨端修改先读[兼容规则](compatibility.md)。
- 助教请求进入 `server/assistant.mjs`，服务端校验访问权限和工具输入。客户端展示建议，涉及原件的改动经确认后进入画板历史。具体路由和依赖见[网页指南](web.md)及[原生云服务](ios-cloud.md)。

## 两端共享的定义

- `shared/routes.ts`、`shared/language.ts` 定义入口路径和语言选择。工具参数与可编辑对象见 `shared/assistant-board-tools.ts` 和 `shared/assistant-artifacts.ts`。
- 性能上报字段与分桶见 `shared/report-shape.mjs`。改动时同步核对同目录的声明文件、浏览器采样和服务端聚合。
- `shared/releases.ts` 和 `shared/journal-layout.ts` 供网页、服务端或原生生成脚本使用。日志排版复用网页的笔迹几何算法。新增跨端定义时避免引入浏览器初始化代码，生成步骤见[来源表](compatibility.md)。
- 新旧网页渲染器的差异集中在[兼容源码](../compat/README.md)，手势与历史记录共用。原生和网页分开实现的原因见[架构决策](decisions/001-native-and-web.md)。
