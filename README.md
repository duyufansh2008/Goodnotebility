<img src="public/nib.svg" alt="" width="88" height="88">

# Goodnotebility

Goodnotebility 是一款开源手写笔记应用，支持网页、iPhone 和 iPad。你可以把讲义放在画板上，直接在原文旁写下推导过程，课后再用关键词找到那一页。

[在线试写](https://miles.bar/write/) · [网页版开发指南](docs/web.md) · [iOS 构建与使用](ios/README.md) · [版本发布](https://github.com/duyufansh2008/Goodnotebility/releases)

## 功能

- **手写与整理**。用 Apple Pencil、手指或鼠标书写，用套索移动和缩放笔迹，在旁边插入文字、公式或图片。
- **文档批注**。导入 PDF、Word 或 PowerPoint，在页面上标记重点，导出带批注的 PDF。
- **本机搜索**。开启搜索后，在设备上识别手写内容和图片。点搜索结果可回到对应画板和位置。
- **备份与同步**。将可编辑的画板保存为文件，也可以授权 Google Drive 在设备间同步。
- **画布助教**。针对笔记提问，查看引用的资料，并在确认后将回答放回画板。使用助教时，所选内容和相关上下文会发送给模型服务。

## 快速上手

打开[网页版](https://miles.bar/write/)，点「试写一笔」即可体验。试写无需登录，刷新后会重置。要保存笔记，请登录 Google 账户并新建画板。iPhone 和 iPad 可用游客模式在本机记笔记。

以批注一份讲义为例，在网页版新建画板，打开「文档」→「导入本机文件」，选中 PDF 后在画板上放置。写完后按用途选择导出方式。

| 你想做什么 | 选择 |
| --- | --- |
| 把批注发给同学 | 在「文档」中选中原 PDF，点「导出批注 PDF」 |
| 换一台设备继续编辑 | 点「导出整个画布」，再在空白画板中导入 `.mileswrite` 文件 |
| 完整备份 iPhone 或 iPad 笔记 | 优先保存为 `.mwpk`，保留原生笔刷、书签和分页批注 |

Goodnotebility 原名 Miles Write。已有 `.mileswrite` 文件可直接打开，无需改后缀。跨端转换时，部分笔刷效果和分页样式可能有差异。

## 安装与运行

### 网页版

准备 Git、Node.js 26、Bun 1.4.5 和 curl。支持浅克隆，两套渲染器都能直接从当前源码构建。首次启动时，开发脚本会联网下载并校验识别模型。访问网站的用户只在启用相关功能时下载模型。

```bash
git clone https://github.com/duyufansh2008/Goodnotebility.git
cd Goodnotebility
bun install --frozen-lockfile
bun run dev --host 127.0.0.1 --port 5173 --strictPort
```

打开 [http://127.0.0.1:5173/write/](http://127.0.0.1:5173/write/) 试写。上述命令只启动网页前端。自建登录、Drive 同步和助教服务请参阅[部署说明](docs/web.md#数据和发布)。

### iPhone 和 iPad

在 macOS 上用 Xcode 27.1 打开工程，选择 `MilesWrite` 方案和 iOS 17 或更高版本的模拟器，按 ⌘R 运行。工程名和应用标识沿用旧版，详见 [iOS 指南](ios/README.md)。

```bash
open ios/MilesWrite.xcodeproj
```

## 参与贡献

[开发入口](AGENTS.md) · [功能索引](docs/architecture.md) · [测试指南](docs/testing.md) · [开发者更新日志](CHANGELOG.md)

1. Fork 仓库，从 `main` 创建分支。
2. 为改动补上测试。网页改动可在仓库根目录运行以下命令，原生改动请按 [iOS 验证步骤](ios/README.md#验证)检查。
3. 提交 Pull Request，说明改动前后的行为、验证方式和测试设备。界面改动请附截图。

```bash
bun run check
bun run check:previous
bun run check:shared
bun run build
bunx playwright install chromium webkit
bun run test:smoke
node tests/ui/board-home.mjs
```

## 许可证

Goodnotebility 的项目代码采用 [GNU 通用公共许可证第 3 版](LICENSE)（`GPL-3.0-only`）。第三方组件、模型和数据保留各自的许可，详见 [Liquid Glass](public/liquid-glass-LICENSE.txt)、[本机搜索](public/write-search-LICENSE.txt)、[iOS 第三方声明](ios/MilesWrite/ThirdPartyNotices.txt)和[手写数据来源](ios/ci/inktext/README.md)。
