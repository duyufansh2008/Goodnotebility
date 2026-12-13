# iOS 账号与云端

## 兼容范围

原生客户端用系统授权窗口登录 Google，用 URLSession 保存 Miles Write 会话。Google 控制台沿用网页已有的 HTTPS 回调 `/write/api/auth/google/callback`。iOS 的 `mileswrite://oauth/complete` 只接收本站的一次性票据，不注册为 Google 回调。管理员密码登录仍调用原有 `admin-session`。账号未登录时仍可在本机书写。

App 为每次授权生成随机 state 和 verifier。系统浏览器仅接收 state、SHA-256 challenge。服务端仍校验原有浏览器 Cookie、Google state、PKCE、用户身份和邮箱验证状态。登录完成后，App 在 60 秒内携带票据、state 和 verifier 发起一次 POST 换取会话。服务器仅在校验成功后接受授权并签发会话。URL 不包含会话 Cookie、Google 令牌或 verifier。个人资料和授权信息不得写入 CI 日志、仓库或发布包。

## 发布

1. 在目标机核对当前运行的 Write 服务、入口脚本、工作目录、版本和路由。仓库模板是 `deploy/milesbar-write-ai.service`，入口为 `/usr/local/lib/milesbar-write/assistant.mjs`。实际运行配置优先。确认 Google 已为网页配置且 `/write/api/` 现有代理覆盖下列端点。不要读取或输出凭据。
2. 保留当前服务目录内 `server/access.mjs` 和 `server/google.mjs` 对应的实际模块原件、权限及校验值。核对源码差异，避免覆盖目标机独有改动。用 SQLite 在线备份接口备份该服务的日志数据库，限制备份访问权限。无需移动凭据、替换签名密钥、清空会话或改动 Nginx。
3. 在与现有部署匹配的依赖及 Node 环境运行 `node --test tests/ios-google.mjs`。测试使用内存数据库、本机 HTTP 和模拟 Google 响应，不连接真实 Google 服务。另执行 `node --check server/access.mjs` 和 `node --check server/google.mjs`。
4. 获准发布后，同步替换这两个模块，先校验再只重启目标服务。启动时新增两张表 `ios_google_flows` 和 `ios_google_tickets`，不改写网页已有表结构。检查服务活动状态、日志中是否出现启动异常及原有匿名会话请求。保留访问日志中对 Google 回调查询参数的屏蔽。
5. 对裸 GET `/write/api/auth/google/ios` 验证无 state/challenge 返回 400。无正确 Origin 的 POST 应返回 403。请勿在命令或工单中放置真实票据。正式验收还需用本人授权的 Google 账号真机测试浏览器取消、拒绝 Drive 权限、授权、退出、重登、跨设备改动画板和断网恢复。

## 备份语义

- Drive 访问范围为 appDataFolder，使用现有 `drive-token`、`X-Write-Subject` 和网页 v1 不可变批次协议。App 只在用户明确选择后上传。手动上传或导入会新建副本。
- 自动备份按账号和本机画板分别开启，远端使用独立画板标识。只追加修改过的对象和删除记录。上传前检查 Drive 变更游标并持久化待重试记录，失败后本机文件保持不变。其他设备修改或移除云端副本时停止自动追加。请先读取云端副本核对，再决定是否重新建立备份。极短并发窗口仍受网页 v1 版本戳冲突规则影响。
- 自动备份在画板打开且有本机变动时运行，关闭应用后不会在后台持续上传。云端更改通过“读取云端画板”导入本机副本，当前不自动合并进正在书写的本机画板。本机快照支持 v1–4 JSON 和分块 v5，Drive 网络协议仍是 v1 不可变批次。手动拉取时原始批次累计上限 256 MiB。前台约每 30 秒检查远端，确认后另存远端副本。无法可靠对应的蒙版或跨页笔迹禁止关联回写。
- 旧资料保留在游客目录。新账号使用按身份分开的本机目录。复制游客画板只生成本机副本，且不会带入云端授权。退出时不删除本机数据。共用设备时注意游客目录可见。
- 应用内“断开 Drive”会删除本站保管的该账号 Drive 刷新令牌，也会影响网页版。不会删除云端或设备上的画板。设备上的原生画板仍可离线访问，退出登录不会清除它们。

## 回滚

回滚时只恢复备份的两个服务模块及原有权限，校验并重启同一服务，重新验证网页会话、网页 Google 登录和画板接口。旧版本不会使用新增表，保留这两张表，避免误删新会话和日志。正常代码回滚无需还原数据库。已签发的普通网页会话沿用其原有有效期，原生新登录需等原生端点重新上线。
