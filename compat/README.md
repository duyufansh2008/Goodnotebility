# 兼容渲染器

「原版」来自 `18f22988ad5b`。首次整理时使用 `54c3b0e` 的构建脚本生成已适配现有输入、数据结构和性能采样的版本。这里保存它与当前渲染器有差异的源码。旧版玻璃效果随附的许可文件也要保留。

[构建脚本](../scripts/build-renderers.mjs)把本次检出的源文件复制到临时目录，再把 `compat/previous/` 覆盖到临时目录的 `src/`。原版和新版依次用 Vite 构建，最后合并资源并删除临时目录。无需 Git 历史，工作树内的 `src/` 保持原样。

- 只改新版渲染时先看 `src/render/` 与 `src/canvas/`。原版专有实现放在 `previous/` 下的对应目录。
- 修改公共接口时检查这里是否有同路径的实现。两端行为相同的代码放回 `src/`，例如手势仲裁在 `src/canvas/navigation.ts`。不要把整份应用复制到这里。
- 先执行 `bun run check:previous` 检查覆盖后的接口，再执行 `bun run build`。用 `node tests/render/render-performance.mjs` 检查模式切换和采样，用 `WRITE_NAV_MODE=previous node tests/canvas/fast-pan.mjs` 检查旧版导航。对照另一份已构建的目录可用 `WRITE_BASE_DIST=/path/to/dist node tests/render/renderers.mjs`。

性能数据和浏览器限制见 [GPU 渲染说明](../docs/gpu-rendering.md)。
