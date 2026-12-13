# 按改动选择测试

先按[开发环境](development.md)安装依赖。下表的脚本在仓库根目录执行，`.mjs` 用 Node，`.ts` 用 Bun。浏览器测试从 `dist/` 读取构建结果，先运行 `bun run build`。清除用于线上验证的 `WRITE_URL` 和 `WRITE_PUBLIC_URL`，使用本机隔离服务。

| 改动 | 从这里开始 | 需要加测的边界 |
| --- | --- | --- |
| 首页、试写 | `node tests/board-home.mjs` | 公开页面、未登录、窄屏、首帧、离线重开 |
| 笔迹与套索 | `node tests/ink-stability.mjs`、`node tests/lasso-erasure.mjs` | 预览、抬笔、擦除、撤销与跨端样例 |
| 文档与存档 | `bun tests/segmented-backup.ts`、`node tests/local-files.mjs` | 离线包就绪、批注、旧版本、清除浏览器数据后恢复 |
| 渲染 | `node tests/renderers.mjs`、`node tests/render-performance.mjs` | 设备丢失、旧渲染模式、统计与省电模式 |
| 云端 | `node tests/ios-google.mjs`、`node tests/drive-sync.mjs`、`node tests/notability.mjs` | 会话隔离、拒绝授权、重试及冲突 |
| 助教 | `node tests/ipad-tutor.mjs`、`node tests/assistant-objects.mjs` | 权限、上下文上限、编辑与撤销 |
| 搜索 | `node tests/search-models.mjs`、`node tests/local-search.mjs` | 未开启时无模型下载、断网重开和定位 |

`bun run test` 运行基础浏览器回归。测试必须使用独立上下文与假数据。Service Worker 已接管页面不代表文档资源已缓存。对只在 WebKit 失败的测试，先确认 Playwright 浏览器版本与系统库匹配。可用 `WRITE_WEBKIT` 指定可执行文件。

原生修改在 macOS 上使用 [XCTest](../ios/README.md#验证)。跨平台工作先核对[生成文件](compatibility.md)。报告运行环境及可观测的行为，分别列出未验证的真实硬件、授权或线上链路。
