# iOS 账号与云端

## 兼容范围

原生客户端用系统授权窗口登录 Google，用 URLSession 保存 Goodnotebility 会话。Google 控制台沿用网页已有的 HTTPS 回调 `/write/api/auth/google/callback`。iOS 的 `mileswrite://oauth/complete` 只接收本站的一次性票据，不注册为 Google 回调。管理员密码登录仍调用原有 `admin-session`。账号未登录时仍可在本机书写。

App 为每次授权生成随机 state 和 verifier。系统浏览器仅接收 state、SHA-256 challenge。服务端仍校验原有浏览器 Cookie、Google state、PKCE、用户身份和邮箱验证状态。登录完成后，App 在 60 秒内携带票据、state 和 verifier 发起一次 POST 换取会话。服务器仅在校验成功后接受授权并签发会话。URL 不包含会话 Cookie、Google 令牌或 verifier。个人资料和授权信息不得写入 CI 日志、仓库或发布包。

## 原生助教

使用管理员登录后的有效会话访问 `/write/api/admin/ask` 和 `/write/api/admin/name`，服务器校验管理员身份和 X-Write-Subject。普通用户手动设置自己的兼容服务。原网页接口保留。部署时核对 `server/assistant.mjs` 对应的线上入口，只替换有变动的代码。可用 `node tests/server/native-admin-ai.mjs` 本地验证匿名、非管理员和会话错配都被拒绝。

## 发布

1. 在目标机核对当前运行的 Write 服务、入口脚本、工作目录、版本和路由。仓库模板是 `deploy/milesbar-write-ai.service`，入口为 `/usr/local/lib/milesbar-write/assistant.mjs`。实际运行配置优先。确认 Google 已为网页配置且 `/write/api/` 现有代理覆盖下列端点。不要读取或输出凭据。
2. 保留当前服务目录内 `server/access.mjs` 和 `server/google.mjs` 对应的实际模块原件、权限及校验值。核对源码差异，避免覆盖目标机独有改动。用 SQLite 在线备份接口备份该服务的日志数据库，限制备份访问权限。无需移动凭据、替换签名密钥、清空会话或改动 Nginx。
3. 在与现有部署匹配的依赖及 Node 环境运行 `node --test tests/server/ios-google.mjs`。测试使用内存数据库、本机 HTTP 和模拟 Google 响应，不连接真实 Google 服务。另执行 `node --check server/access.mjs` 和 `node --check server/google.mjs`。
4. 获准发布后，同步替换这两个模块，先校验再只重启目标服务。启动时新增两张表 `ios_google_flows` 和 `ios_google_tickets`，不改写网页已有表结构。检查服务活动状态、日志中是否出现启动异常及原有匿名会话请求。保留访问日志中对 Google 回调查询参数的屏蔽。
5. 对裸 GET `/write/api/auth/google/ios` 验证无 state/challenge 返回 400。无正确 Origin 的 POST 应返回 403。请勿在命令或工单中放置真实票据。正式验收还需用本人授权的 Google 账号真机测试浏览器取消、拒绝 Drive 权限、授权、退出、重登、跨设备改动画板和断网恢复。

## 从 Google Drive 导入 Notability

网页、iPhone 和 iPad 共用独立的只读授权。发布前在 Google Cloud 的 OAuth 数据访问范围中声明 `https://www.googleapis.com/auth/drive.readonly`，按 Google 对受限权限的要求完成审核或配置测试用户。沿用当前回调和 Drive API。普通登录不请求此权限。用户点击「同步 Notability」才发起授权。设备直接从 Google 下载，服务器通过 `notability-token` 按登录账号换取访问令牌，不接收备份内容。断开连接会移除单独保存的刷新令牌，不会删除文件或更改画板自动同步。

网页查找名为 Notability 的目录及子目录。iOS 从「设置 → 账户 → 同步 Notability」打开 Drive 文件夹选择器，用户确认后读取所选目录及子目录。每个 PDF 或 .note 文件按 Drive ID 和版本在本机去重，更新后另建画板。文件上限 128 MiB。支持二进制 Session.plist 中的手写曲线及单个内嵌 PDF，笔宽、纸张和批注位置可能有差异。录音、贴纸和复杂排版不还原，建议用 PDF 保留外观。跨设备导入记录相互独立。新增画板仍适用已有的画板同步设置。

## 备份语义

- 在「设置 → 账户」开启「Google Drive 画板同步」，账号书架中支持跨端格式的未归档画板会在前台与 Drive 双向同步。游客空间和含录音的画板保留在本机。Drive 访问范围为 appDataFolder，沿用 `drive-token`、`X-Write-Subject` 和网页 v1 批次协议。
- 前台同步比较共同基线、本机内容和远端变更。独立修改自动合并，冲突可在打开对应画板后处理。合并前核对本机快照并保存历史版本。云端删除时保留本机原件。
- 「同步常用偏好」可独立开启。Google Drive 保存外观、书写、Apple Pencil 操作、专注模式、低功耗、阅读字号、更新日志语言等偏好。打开助教的手势和性能采样开关也会同步，可能改变另一台设备的采样状态。
- 偏好同步不包含权限、识别开关与索引、学习样本、自动命名、长按发送截图开关、助教密钥与对话、诊断显示开关或采样记录。退出账号会暂停同步，本机画板继续保留。
- Drive token 仅保存在内存中。云端使用网页协议的文件及批次限制。仅原生支持的批注、书签或公式需要 .mwpk 保存，遇到这些内容会拒绝有损的网页导出。

## 回滚

回滚时只恢复备份的两个服务模块及原有权限，校验并重启同一服务，重新验证网页会话、网页 Google 登录和画板接口。旧版本不会使用新增表，保留这两张表，避免误删新会话和日志。正常代码回滚无需还原数据库。已签发的普通网页会话沿用其原有有效期，原生新登录需等原生端点重新上线。
