# Goodnotebility 开发入口

先看 `git status -sb` 和当前分支。并行任务用独立分支和工作树，不覆盖其他人的未提交修改。下列命令都从仓库根目录执行。

1. 从[功能索引](docs/architecture.md)找到负责行为的文件和使用方。网页、原生、服务端分别有 [src](src/AGENTS.md)、[ios](ios/AGENTS.md)、[server](server/AGENTS.md) 的局部说明。
2. 涉及存档、同步、工具定义、模型或生成文件时，先对照[兼容规则](docs/compatibility.md)。修改来源，再生成受影响的文件。保持旧笔记可读、账户隔离、撤销语义和本机搜索隐私。
3. 按[测试指南](docs/testing.md)选覆盖改动的最小集合。首次配置见[开发环境](docs/development.md)。区分实际通过、环境缺失和未运行。浏览器模拟笔输入不能证明真机延迟。
4. 交付前查看 `git diff --check`、`git diff --stat` 和新增文件。提交独立分支并发起 PR，说明改了什么、如何复现和验证。开发流程变更记入 [CHANGELOG.md](CHANGELOG.md)，产品变更维护对应平台日志。合并、部署、签名及正式发布分别按维护者授权执行。

调试默认使用临时数据和本机测试服务。不要把真实画板、模型密钥、登录令牌、签名材料或个人信息写入代码、测试样例和日志。
