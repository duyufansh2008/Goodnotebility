# Miles 手写画布

独立手写子站，入口为 `/write/`。Svelte 5 管理工具栏，TypeScript 和 Canvas 2D 处理笔输入。触控笔和鼠标左键可书写或擦除，单指拖动平移，双指缩放。桌面可用鼠标中键拖动或滚轮平移，Ctrl 或 Command 加滚轮缩放。画布根据绘制耗时调整分辨率，交互停止后恢复高清，按屏幕刷新调度，目标最高 120 Hz。

同一笔停留约 450 毫秒可整理成直线、圆、正方形或长方形，抬笔前拖动可调整。玻璃控件沿用 [Liquid Glass UI 的 WebGL2 引擎](https://github.com/bilalgursen/liquid-glass/blob/bd3f6213581817b8f376e4183882c1b5e5683b1c/src/components/liquid-glass/engine.ts)，使用真实画布局部作为折射纹理。粗细滑杆沿用同版本 Slider 的绘制、弹簧及光学代码，文档和更多菜单按 GlassMenu 的行布局与按钮展开动效适配 Svelte。上游 MIT 许可随站点发布。

点击工具可设置粗细，铅笔和荧光笔分别保存选色。文字工具支持点按插入、再次编辑、多行输入和删除。文字和墨迹按创作顺序叠加，同步支持橡皮、撤销和备份。

## 本地验证

使用 Bun 安装锁定依赖，运行 `bun install --frozen-lockfile`、`bun run check` 和 `bun run build`。安装 Playwright 的 Chromium、WebKit 及宿主依赖后运行 `bun run test`。测试使用独立浏览器上下文；设置 `WRITE_URL` 可验证线上同一条路径。设置 `WRITE_WEBKIT` 可指定本地 WebKit 可执行文件。自动测试使用合成 Pencil 采样，端到端延迟与真实手掌接触需在 iPad 上测量。

## 数据和发布

IndexedDB 按笔保存，备份可从右侧文档菜单导出和导入。荧光笔及橡皮作为按时间排序的矢量笔划保存，可逐笔撤销。导入保留当前内容并按笔划 ID 去重。只在浏览器收到实际 `twist` 值时应用笔杆旋转。

左上角用 Liquid Glass UI 的原版 GlassSelect 切换画板。原有笔记沿用画板 1，各画板分别保存内容与视角。导入 PDF 或图片时会询问目标画板。选当前画板后可以拖动占位框或用方向键微调，确认后显现资料。选新建画板会直接打开下一编号的画板。

右侧「文档」可从本机打开 PDF、照片、DOCX 或 UTF-8 TXT，菜单会列出当前画布的全部文件，点文件名可将首页或照片居中。PDF 进入视野时，右下角显示当前页码，拖动可翻页，轻点可展开页码滑轨。左下角保留撤销和重做，画布缩放使用双指或桌面触控板。每个文件作为画布背景，笔迹和输入的文字叠在上方。复制 PDF 文件后，在画布按 ⌘V 或 Ctrl+V 即可导入。触屏可选「文档 → 粘贴 PDF」，按提示使用系统粘贴菜单。来源应用若只提供链接或预览，可改用「导入本机文件」。原 PDF 在 IndexedDB 保留，可选择一份导出带页内批注的副本。「导出整个画布」直接下载一个可编辑的 `.mileswrite` 文件，保存画板上的全部对象、页图、原 PDF、工具设置和当前视图。清理网站数据后，在空画板使用「导入本机文件」或「导入画布备份」打开它即可接着写。已有内容的画板沿用按 ID 合并的规则。旧版备份仍可读取。文件保存当前画布内容，撤销和重做的会话记录不写入文件。画板文件沿用 256 MB 的读写上限，超过限制会在下载前提示。照片格式取决于浏览器的解码支持，DOCX 的复杂版式可能与桌面 Word 有差异。单文件上限 40 MB、120 页，页图超过内存预算时会提示拆分。文件解析、批注和导出全部在浏览器执行，Word 排版页限制网络资源。离线缓存就绪后，断网也可以导入和导出。针对本地文件的回归可运行 `node tests/local-files.mjs`。

前端提供 `dist/` 构建产物。Nginx 路由见 `deploy/write.conf`，其别名指向独立发行软链接。首次安装离线缓存后可断网重开。旧离线脚本仍控制普通入口时，访问同源的 `/write/open.html` 可载入新版本并沿用本机笔记。发布更新时保留上一版静态资源，替换发行软链接。发布记录在 `src/releases.ts`，新条目按稳定 ID 写入共享更新日志。点击工具栏的历史图标即可打开，旧地址 `/write/changes.html` 也直接进入日志。通过左上角画板选择器回到个人画板。

首次进入需要联网输入邀请码。普通用户可以查看共享更新日志，管理员可以书写、擦除、导入和修改文字。登录会话有效期为七天，个人画板仍在本机。已登录设备离线时可打开个人画板及上次读过的日志副本。管理员首次打开日志会导入该浏览器旧日志的本地编辑。通过右上角「退出登录」即可更换身份。

服务端使用与助教相同的回环监听。运行 `bun run build:server`，将单文件 `dist-server/assistant.mjs` 安装到服务的 ExecStart 路径。systemd 通过 `invites` credential 读取带盐的邀请码校验值及离线签名私钥，日志和会话保存在 `StateDirectory` 下的 SQLite 数据库。安装新环境时，用 `node server/invites.mjs <私有凭据文件> public/offline-key.json` 从标准输入读取含 user 和 admin 的 JSON，再构建静态文件。只将公钥放入构建。共享日志和身份回归使用隔离数据库运行 `node tests/shared-journal.mjs`。

## 画布助教

用铅笔或鼠标在画布上绕一个小团，停在笔尾，或抬笔后立即用笔尖或手指在团上按住。出现 OpenAI 图标时松开会保留笔迹。继续按到花朵展开，就会把此刻可见的画布截图交给 totokens.cc 的 `gpt-6.2-sol`，自动讲解或回答画布上的问题。也可用「工具栏 → 询问画布助教」先预览再提问。提问时显示上传、思考和回答状态，正文随模型输出追加。问题和回答支持行内和独立 LaTeX 公式。底部输入栏可针对同一画面追问。截图包含可见文档页、图片、手写和文字；对话仅保留在当前面板中。离线书写与导出仍在本机处理。

同源 POST 接口为 `/write/api/ask`。`Accept: text/event-stream` 请求返回 thinking、delta、done 或 failure 事件，旧页面仍可读取 JSON 答案。将 `server/assistant.mjs` 安装为 `/usr/local/lib/milesbar-write/assistant.mjs`，密钥以 0600 写入 `/etc/milesbar-write/ai-key`，由 `deploy/milesbar-write-ai.service` 通过 systemd credential 读取。Nginx 使用 `deploy/write.conf` 代理到回环地址。服务限制图片大小、提问频率和并发数。AI 手势及读图流程的浏览器测试为 `node tests/assistant.mjs`。
