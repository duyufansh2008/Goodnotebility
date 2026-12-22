# 助教和题目本

- `DeskTutor.swift` 管当前编辑器的面板和命名任务。`AssistantPanel.swift` 展示请求和预览，`AssistantService.swift` 处理服务调用。外发前确认提供方、授权与实际发送内容，切换账户后不能将旧回复写入新笔记。
- `DeskQuestions.swift` 接收已保存的对象增量或用户圈选，按工作区交给 `QuestionIntake.swift` 和 `TutorMistakes.swift`。每批独立。已保存的增量归窗口的 SavedQuestionScans 管理，换笔记后仍按来源处理。窗口释放、账户或工作区失效、笔记移除或归档时取消。圈选操作和错误提示只属于当前编辑器。回到原题前重查对象和页定位。
- `TutorRequestState.swift` 管请求和重试身份，`TutorReplyFeedback.swift` 观察流式进度，`TutorSpeech.swift` 独占朗读。附件与历史见 `TutorAttachments.swift` 和 `TutorHistory.swift`。中断后校验当前对话、画布和工作区，不能让旧请求清空重试。
- 工具请求见 `AssistantTools.swift`，写回见 `TutorDelivery.swift`。预览不修改原件，写入经核准的画布事务并保留撤销。不能从响应中直接解析本机文件路径。

核对 AssistantSessionTests、AssistantTests、TutorContextTests、TutorPracticeTests、TutorSourcesTests 和 TutorStudioTests。涉及外发权限或接收方时独立验证。
