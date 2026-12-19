# 开发环境

所有代理按[专用 Mac 调度说明](macos-runner.md)运行以下命令。开发服务器仅用于编辑、审查和调度。

在根目录使用 Node.js 26、Bun 1.4.5、Git 和 curl。安装及试写命令见 [README](../README.md#安装与运行)。在同一台机器并行开发时可用 `git worktree add -b <分支名> <新目录> origin/main`，按提交和检查范围合并重复任务。

| 目的 | 命令 | 产物或前提 |
| --- | --- | --- |
| 锁定安装 | `bun install --frozen-lockfile` | 使用仓库的 bun.lock |
| 本机启动 | `bun run dev` | 打开终端给出的地址下的 `/write/` |
| 类型检查 | `bun run check` | Svelte 与 TypeScript |
| 原版渲染器类型检查 | `bun run check:previous` | 在临时目录检查覆盖后的源码 |
| 跨端资源检查 | `bun run check:shared` | 图标、更新日志、工具定义与笔迹参考 |
| 网页构建 | `bun run build` | `dist/`，含[两套渲染器](../compat/README.md)，支持浅克隆 |
| 服务端构建 | `bun run build:server` | `dist-server/assistant.mjs` |
| 浏览器环境 | `bunx playwright install chromium webkit` | 在专用 Mac 的外置卷上复用浏览器 |
| 原生客户端 | [iOS 构建与验证](../ios/README.md) | 专用 Mac、Xcode 27.3 与项目依赖 |

开发服务器和生产构建都会准备静态识别资源。首次运行需联网，`scripts/search-assets.mjs` 校验下载内容。默认缓存路径是 `node_modules/.cache/write-ocr`，可设置 `WRITE_MODEL_CACHE` 指向已有缓存。不要提交下载缓存或构建目录。

本机网页预览不提供真实 Google、Drive 或模型服务。浏览器回归使用 `tests/fixtures/accounts.mjs` 创建隔离服务和身份。修改源码后先重建，避免测试旧的 `dist/`。
