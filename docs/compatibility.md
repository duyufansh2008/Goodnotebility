# 跨端兼容与生成文件

## 需要保留的数据

- 品牌名称是 Goodnotebility。保持 `/write/`、PWA id、`mileswrite` URL scheme、`bar.miles.MilesWrite` 应用标识、现有 IndexedDB 名称与本机偏好键。改名时不要对协议字面量全局替换。
- `.mileswrite` 继续读 v1–5，旧 JSON 使用 `miles-write`，分段格式以 `MilesWrite/5` 和换行开头。跨端更改对照 `src/board-file.ts`、`src/ink.ts`、`ios/MilesWrite/WebBoard.swift`。测试旧文件、新文件、截断输入、带批注的 PDF 和空画板恢复视图。原生完整备份使用 `.mwpk`。
- Drive 对照 `src/drive-sync.ts` 和 `ios/MilesWrite/CloudDrive.swift`。验证合并顺序、删除记录、重复拉取、断线重试、账户切换和未确认上传。旧数据需要迁移时提供可回退的读取路径。

## 修改来源后再生成

命令从仓库根目录执行。只重建受影响的内容，提交对应的受版本控制产物。检查失败先看源文件差异。

| 来源 | 更新命令 | 检查与产物 |
| --- | --- | --- |
| `src/Icon.svelte`、`src/AssistantMark.svelte`、`public/nib.svg` | `node ios/ci/icons.mjs` | `node ios/ci/icons.mjs --check` 核对原生 SVG |
| `public/nib.svg` | `node scripts/export-icon.mjs` | 核对 192、512、1024 像素的安装图标 |
| `src/releases.ts`、`src/locales/journal.ts` | `node ios/ci/journal.mjs` | `node ios/ci/journal.mjs --check` 核对 JournalReleases.json，网页构建发布静态日志 |
| `server/canvas-tools.mjs` | `node ios/ci/tutor.mjs` | `node ios/ci/tutor.mjs --check` 核对 TutorTools.json |
| `src/ink.ts`、`src/shapes.ts`、`src/ai-gesture.ts` | 确认算法变化后执行 `bun ios/ci/check-ink-model.ts --update` | `bun ios/ci/check-ink-model.ts` 核对 InkModelTests.swift |
| 玻璃着色器 | `node scripts/compile-glass.mjs` | 比较 `src/render/generated/`，验证两种渲染模式 |

原生端导出测试样例后，用 `bun ios/ci/check-board.ts <样例文件>` 验证网页读取、重新导出和视图一致性。此检查需要原生测试生成的特定样例。
