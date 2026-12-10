# Miles 手写画布

独立静态子站，入口为 `/write/`。Svelte 5 管理工具栏，TypeScript 和 Canvas 2D 处理笔输入。仅触控笔可书写或擦除，单指拖动平移，双指缩放。桌面可用滚轮平移，Ctrl 或 Command 加滚轮缩放。画布根据绘制耗时调整分辨率，交互停止后恢复高清，按屏幕刷新调度，目标最高 120 Hz。

同一笔停留约 450 毫秒可整理成直线、圆、正方形或长方形，抬笔前拖动可调整。玻璃控件沿用 [Liquid Glass UI 的 WebGL2 引擎](https://github.com/bilalgursen/liquid-glass/blob/bd3f6213581817b8f376e4183882c1b5e5683b1c/src/components/liquid-glass/engine.ts)，使用真实画布局部作为折射纹理。上游 MIT 许可随站点发布。

## 本地验证

使用 Bun 安装锁定依赖，运行 `bun install --frozen-lockfile`、`bun run check` 和 `bun run build`。安装 Playwright 的 Chromium、WebKit 及宿主依赖后运行 `bun run test`。测试使用独立浏览器上下文；设置 `WRITE_URL` 可验证线上同一条路径。设置 `WRITE_WEBKIT` 可指定本地 WebKit 可执行文件。自动测试使用合成 Pencil 采样，端到端延迟与真实手掌接触需在 iPad 上测量。

## 数据和发布

IndexedDB 按笔保存，备份可从右侧画布选项导出和导入。荧光笔及橡皮作为按时间排序的矢量笔划保存，可逐笔撤销。导入保留当前内容并按笔划 ID 去重。只在浏览器收到实际 `twist` 值时应用笔杆旋转。

线上只提供 `dist/` 构建产物。Nginx 路由见 `deploy/write.conf`，其别名指向独立发行软链接。首次安装离线缓存后可断网重开。旧离线脚本仍控制普通入口时，访问同源的 `/write/open.html` 可载入新版本并沿用本机笔记。发布更新时保留上一版静态资源，替换发行软链接。测试版发布记录在 `public/changes.html`。
