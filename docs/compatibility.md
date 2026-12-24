# 跨端兼容与生成文件

## 需要保留的数据

- 品牌名称是 Goodnotebility。保持 `/write/`、PWA id、`mileswrite` URL scheme、`bar.miles.MilesWrite` 应用标识、现有 IndexedDB 名称与本机偏好键。改名时不要对协议字面量全局替换。
- 网页和内部传输继续读 v1–5，旧 JSON 使用 `miles-write`，分段格式以 `MilesWrite/5` 和换行开头。跨端更改对照 `src/storage/board-file.ts`、`src/ink/ink.ts`、`ios/MilesWrite/Storage/WebBoard.swift`。测试旧文件、新文件、截断输入、带批注的 PDF 和空画板恢复视图。iOS 1.8.1 起外部可编辑笔记统一使用 `.mwpk`。分页使用 v4，私有共享资源快照使用 v5。旧的本机画板保留，iOS 不再导入或导出网页画板文件。Drive 的分页记录包含页序和纸张纹理，旧客户端无法识别时须拒绝覆盖。
- Drive 对照 `src/sync/drive-sync.ts` 和 `ios/MilesWrite/Sync/CloudDrive.swift`。验证合并顺序、删除记录、重复拉取、断线重试、账户切换和未确认上传。旧数据需要迁移时提供可回退的读取路径。

## 调整模块时的写入边界

- 以工作区、账户世代、当前画板、笔记 ID 和目录共同识别目标。完成后台读取后重新检查归属，过期结果只能清理自己持有的临时文件。只读投影不得作为完整笔记写回。
- 笔迹与对象的同一次操作必须共用撤销边界。保存使用同一文件回执和事务，先完整写入，再发布索引和持久化变更。不要独立改写检查点、附件或旧档指针。核对[提交边界](../ios/NOTEBOOK-COMMIT-BOUNDARY.md)和[变更记录](../ios/NOTEBOOK-CHANGESETS.md)。
- 引用、镜像、搜索和同步各自消费已授权的数据。退出、重锁和切换笔记后不能复用旧授权。外发、归档、恢复及工作区变化独立全量验证，模拟器不能证明真实云端、权限与低电量行为。

## 修改来源后再生成

命令由[专用 Mac 工作流](macos-runner.md)从仓库根目录执行。只重建受影响的内容，提交对应的受版本控制产物。检查失败先看源文件差异。

新增网页日志按[更新说明](changelog.md)提交三语条目。下表中的网页日志来源由发布准备补丁更新，普通 PR 无需为新条目单独生成快照。

| 来源 | 更新命令 | 检查与产物 |
| --- | --- | --- |
| `src/components/Icon.svelte`、`src/assistant/AssistantMark.svelte`、`public/nib.svg` | `node ios/ci/icons.mjs` | `node ios/ci/icons.mjs --check` 核对原生 SVG |
| `public/nib.svg` | `node scripts/export-icon.mjs` | 核对 192、512、1024 像素的安装图标 |
| `shared/releases.ts`、`src/locales/journal.ts` | `node ios/ci/journal.mjs` | `node ios/ci/journal.mjs --check` 核对 JournalReleases.json，网页构建发布静态日志 |
| `server/canvas-tools.mjs` | `node ios/ci/tutor.mjs` | `node ios/ci/tutor.mjs --check` 核对 TutorTools.json |
| `src/ink/ink.ts`、`src/ink/shapes.ts`、`src/ink/ai-gesture.ts` | 确认算法变化后执行 `bun ios/ci/check-ink-model.ts --update` | `bun ios/ci/check-ink-model.ts` 核对 InkModelTests.swift |
| 玻璃着色器 | `node scripts/compile-glass.mjs` | 比较 `src/render/generated/`，验证两种渲染模式 |

原生端导出测试样例后，用 `bun ios/ci/check-board.ts <样例文件>` 验证网页读取、重新导出和视图一致性。此检查需要原生测试生成的特定样例。
