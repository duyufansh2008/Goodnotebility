# 网页客户端

本目录的所有测试和构建均由[专用 Mac 工作流](../AGENTS.md#所有代理共用的-mac-测试规则)执行。并行代理先查同一提交的现有运行。

- 先从 `main.ts`、`app/Entrance.svelte` 和 `app/Workspace.svelte` 分清公开试写、个人画板、设置和日志。试写不能进入个人存储。保留 `/write/` 路由和离线入口。
- 笔输入在 `canvas/canvas.ts`。同一次触摸可能有 Pointer 和 Touch 两套事件，手写笔优先，第二指接管时取消临时笔迹。只将实测点入库。缩放、翻页和文件双指手势由两套渲染器共用的 `canvas/navigation.ts` 处理。检查落笔、抬笔交接、撤销、重做和重载。
- 编辑操作通过 `canvas/App.svelte` 的 `commit` 提交，撤销栈由 `canvas/history.ts` 管理。文字编辑在结束时只记录已应用的变更。同步回放不应作为一次新的本地编辑重新上传。显示、选取、导出和恢复要遵守同一坐标与擦除顺序。
- 保持已有 Liquid Glass、低功耗回退和按需加载。界面文案同时检查简中、繁中和英文。动画回归检查首个可见帧和结束帧。
- 搜索仅在本机处理，首次启用才为用户下载模型。普通离线包不应包含搜索模型。变更离线资源时一并查看 `worker.js` 和根目录的 `vite.config.mjs`。
- 渲染 API 修改先看[兼容源码](../compat/README.md)。从根目录运行 `bun run check`、`bun run check:previous` 和 `bun run build` 验证两套构建，按[测试指南](../docs/testing.md)选分组。
- 网页文案在 `locales/messages/`，按录音、文档、搜索、助教等功能选表。简体中文键对应繁体中文和英文，保留占位符、标点及首尾空格。仅跨功能操作放入 `common.ts`。新增功能表在 `locales/messages.ts` 导入一次，`tests/server/language-catalog.mjs` 自动发现各表并检查遗漏、重名和参数。
