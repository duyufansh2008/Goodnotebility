# 提交一条更新说明

每个任务创建自己的文件，文件名使用一次生成的 UUID，去掉连字符，统一为小写。修订同一项时沿用该文件。Issue 可在正文用 `#编号` 引用，也可不填。关联 PR 和关闭条件写在 PR 说明里。

```sh
mkdir -p changes/ios
id=$(uuidgen | tr -d '-' | tr 'A-Z' 'a-z')
printf '%s\n' '恢复笔记后仍停留在当前画板。' > "changes/ios/$id.md"
```

| 路径 | 内容 | 汇总去向 |
| --- | --- | --- |
| `changes/ios/<id>.md` | 用户能看到的原生变化 | `ios/CHANGELOG.md` 和标签发布说明 |
| `changes/development/<id>.md` | 工程、测试和开发流程 | 根目录 `CHANGELOG.md` 的开发段 |
| `changes/server/<id>.md` | 服务端变更 | 根目录 `CHANGELOG.md` 的服务端段 |
| `changes/web/<id>.json` | 网页画板日志的标题和正文，依次为简中、繁中、英文 | 三语网页日志及 iOS 内置快照 |

Markdown 文件只写一行 UTF-8 正文，以换行结尾，不加标题或列表前缀。跨平台改动按实际受众各建一项，使用不同 ID。网页示例为

```json
{
  "title": ["恢复笔记", "復原筆記", "Restore notes"],
  "body": ["恢复后仍停留在当前画板。", "復原後仍停留在目前的畫板。", "Stay on the current board after restoring a note."]
}
```

专用 Mac 的轻量检查核对格式、重复标识和同平台重复正文。原生与工程条目不计入原生业务文件数。仍按实际路径检查交叉，重复使用同名文件不会自动合并。队列用合并后的源码树复查内容。原有开放分支的集中日志照常核对冲突。

合并预览会与主线比较，禁止改写、删除或挪动版本目录里的归档文件。已归档的原生、服务端和开发正文须保留在对应版本下，网页的稳定标识和三语标题、正文须与内置快照一致。新增网页记录可以改变旧条目的位置。历史上没有独立条目的版本和原有未发布区无需补档。

## 发布准备

有发布准备授权时，在 GitHub Actions 的「更新日志」选择 main，指定平台、版本和日期。也可执行以下调度，参数替换为本次版本。平台各自归档，网页、服务端和开发批次可用三段日期标识，如 `2026.12.21`。

```sh
gh workflow run changelog.yml --ref main -f platform=ios -f version="$VERSION" -f date="$DAY"
```

工作流在临时检出内按文件名排序，运行 `tools/ci/changelog.py prepare`。它只上传当前主线对应的补丁，不推送、打标签或发布。只需预览时，在专用 Mac 的工作流使用 `python3 -B tools/ci/changelog.py preview ios`。正式准备按以下步骤处理。

1. 从该运行下载 `changelog-<提交号>`。在相同基线的独立发布准备分支审阅并应用 `git apply --index changelog.patch`，与对应版本信息一起提交 PR。新条目按平台移动至同目录的版本子目录，保留原始 ID 和文字。再次汇总同一版本不会重复记录。出现新条目或基线变化时重新核对发布范围。
2. iOS 同时收录旧版「未发布」段。网页会追加稳定标识，保持历史顺序，更新三语日期并通过原有 `ios/ci/journal.mjs` 生成和复核 `JournalReleases.json`。审核旧笔迹锚点及文案时参阅[兼容规则](compatibility.md)。
3. 合入后仍按平台规则另行取得发布授权。iOS 打标签的提交不能遗留待汇总的原生条目。原有精确版本和预发布后缀回退、校验文件及指向提交的页尾保持不变。
