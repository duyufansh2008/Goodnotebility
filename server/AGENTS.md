# 服务端

本目录的所有测试和构建均由[专用 Mac 工作流](../AGENTS.md#所有代理共用的-mac-测试规则)执行。并行代理先查同一提交的现有运行。

- 入口 `assistant.mjs`，会话与权限在 `access.mjs`，Google 授权在 `google.mjs`。工具定义见 `canvas-tools.mjs`，流式代理见 `chatkit-proxy.mjs` 和 `chatkit/app.py`。
- 保留来源、会话、账户归属、大小和速率检查。不要根据客户端传入的角色信任管理员请求。识别与搜索索引留在客户端。模型请求只发送当前功能明确选取的内容。
- 调整工具参数时检查网页校验与 iOS 工具清单。性能统计同时核对请求字段、分桶和聚合。先用测试中的本地服务及临时数据库验证，禁止用生产凭据跑测试。
- 从仓库根目录运行 `bun run build:server`。它构建 Node 入口，Python ChatKit 依赖另见 `chatkit/requirements.txt`。部署边界见[云服务说明](../docs/ios-cloud.md)。
- 工具输入与助教产物定义在 `shared/assistant-*.ts`。性能字段和分桶在 `shared/report-shape.mjs`。修改后运行 `bun run test:server` 和 `bun run check:shared`。
- 助教的客户端可见回复与网页共用 `shared/assistant-messages.ts`，按本次请求的语言调用 `translateFrom`。发给模型的指令仍由 `tutor-prompts.mjs` 读取 `shared/tutor-prompts.json`。三语回归见 `tests/server/language-catalog.mjs` 和 `tests/server/native-admin-ai.mjs`。
