# Jotfinch 同步服务

0.2.0 为每位登录用户建立独立的个人空间。服务器负责认证、按账号同步和转发图片。只能部署在可信环境，服务端可以读取正文。开发和生产环境应分别使用独立的登录应用、数据库、存储桶及服务地址。

## 使用 Release 部署

准备 Node.js 22.19 或更高版本、pnpm 10.30.3。在新目录中解压两个发布包，安装锁定版本的服务端依赖。解压时确保 Web 目录下直接包含 `index.html`。

```sh
tar -xzf jotfinch-server.tar.gz
pnpm install --prod --frozen-lockfile --filter @jotfinch/server
unzip jotfinch-web.zip -d web
cp apps/server/.env.example /etc/jotfinch.env
chmod 600 /etc/jotfinch.env
```

首次部署时在受保护的环境文件中配置下列字段。升级时保留已有文件和密钥，先备份数据库，再运行迁移。

| 参数 | 配置 |
| --- | --- |
| `NODE_ENV`、`PUBLIC_ORIGIN` | 生产使用 `production` 和无尾斜杠的 HTTPS 根地址。测试可使用 `http://localhost:3031` |
| `WEB_ROOT` | Web 解压后的绝对路径，应用挂在站点根目录 |
| `OIDC_ISSUER` | 当前 realm 的 HTTPS issuer，必须提供同一 issuer 路径下的 discovery、授权、令牌及 JWKS 端点 |
| `OIDC_CLIENT_ID`、`OIDC_CLIENT_SECRET` | 本服务专属的机密客户端，启用授权码和 S256 PKCE，禁用密码直连、隐式授权和自助注册 |
| `OIDC_REDIRECT_URI` | 与统一登录后台登记完全相同的 `PUBLIC_ORIGIN/api/auth/oidc/callback` |
| `OIDC_AUDIENCE` | 仅添加至 access token 的应用 audience。默认 scope 应含 basic、profile、email，签名算法使用 RS256 |
| `SESSION_SECRET` | 用随机源生成至少 32 字节，编码成安全文本并长期保存。更换后所有会话失效 |
| `DATABASE_URL` | 推荐指向独立的 PostgreSQL 数据库，使用 TLS，应用角色需要创建表和 Drizzle 迁移跟踪 schema 的权限 |
| `SQLITE_PATH` | 没有配置 PostgreSQL 时使用，指向专用持久目录下的文件，备份时要包含已提交的 WAL |

```sh
node --env-file=/etc/jotfinch.env apps/server/dist/migrate.js
node --env-file=/etc/jotfinch.env apps/server/dist/index.js
```

第一条只适用于 PostgreSQL。两种数据库在启动时均自动应用未执行的迁移。使用非特权用户运行服务，默认监听 `127.0.0.1:3031`。可用 `GET /health` 和 `GET /api/auth/oidc/status` 检查进程及配置，再用两个测试账号验证真实登录和相互隔离。

在 Keycloak 客户端设置中，把 `PUBLIC_ORIGIN/api/auth/oidc/signed-out` 的完整地址登记为允许的注销后回调。普通登录沿用已有统一登录，退出 Jotfinch 只撤销当前应用会话。Web、Android 和鸿蒙切换账号时，可以选择继续使用现有统一登录，或明确确认退出浏览器中的 Aimo 统一登录。后者可能让其他应用需要重新登录。Mac 使用独立的临时浏览器会话换号。

鸿蒙客户端沿用移动端的 `client=android` 和 `jotfinch://auth/callback`。华为浏览器可能不执行换号后的自定义协议跳转。服务端对标识为 OpenHarmony 的移动浏览器显示「返回 Jotfinch」页面，自动唤起应用受限时可手动点击。页面仅包含一次性票据，须在一分钟内返回应用。部署此版本服务端后生效，已有客户端不需要修改登录地址。

当前版本只运行一个服务进程。临时登录事务、原生交换票据、图片链接和连接状态保存在内存，重启后须重新获取。会话摘要保存在数据库，授权有效期为 30 天。退出会撤销当前应用会话，切换账号会向统一登录发起重新认证。不要把凭据或用户数据放在 Web 目录内。

## 反向代理与附件

- 同源 HTTPS 代理应转发原始 Host，关闭 `/api/events` 的缓冲，空闲超时大于 20 秒，允许 10 MiB 图片。禁止外部直接访问后端端口。关闭登录回调、临时图片路径和授权参数日志，隐藏 Cookie、Authorization、响应 Location 与请求体。限制登录请求速率。
- 配置示例中的五个 S3 字段启用私有图片，支持 JPEG、PNG、WebP，单个文件最大 10 MiB。授权范围仅需目标桶 `attachments/*` 的 `s3:GetObject` 与 `s3:PutObject`。按账号写到 `attachments/<userId>/<attachmentId>`。服务端转发，浏览器不要求对象存储跨域配置。未设置 `S3_BUCKET` 时文字同步正常可用。
- 0.1.x 的共享笔记、回执和附件保留在独立历史空间。升级不会自动授权给首个登录账号。需要查看旧数据时，可用备份在隔离的非生产环境按旧密钥模式打开。历史模式仅在不配置 OIDC、设置独立 `JOTFINCH_SYNC_KEY` 且非生产时启用。生产实例拒绝共享密钥。
- 软删除记录、操作回执和附件目前长期保留。监控磁盘使用量，备份数据库和桶，定期演练恢复。

## 就绪检查与恢复

- 用 `GET /health` 检查进程，用 `GET /ready` 检查数据库可读性。就绪失败返回 503。PostgreSQL 最多 5 个连接，获取连接、单条语句和等待锁分别限制为 8、12 和 5 秒。
- 有 API 请求时每分钟输出 `api_minute`，包含请求数、5xx 和 413 计数、P95 耗时所在区间的上界、最大分页字节数、已上传附件字节、采样到的最大排队数和事件流数。慢请求（至少 1 秒）、5xx、413 额外输出 `api_warning`。启动及每小时采集 PostgreSQL 笔记、回执、检查点表的占用量 `database_bytes`。日志不记录正文、用户、完整路径和票据。
- 升级前备份数据库，校验备份可读，并保留旧运行目录。迁移 `0002_sync_marks` 仅新增表，旧服务端可以在迁移后的数据库上运行。切回旧版时保留新增表。备份要覆盖所有表和迁移记录，附件桶另行备份。不要按时间直接删除回执和检查点。
- 演练时将备份恢复到隔离库，检查 `/ready`，用测试账号写入、分页、重放同一操作，并核对旧进度触发的全量对账。旧端兼容及分页约定见[同步协议](../../docs/protocol.md)。

## 源码验证

仓库根目录执行 `pnpm install --frozen-lockfile`、`pnpm typecheck`、`pnpm test`、`pnpm build`。可设置 `JOTFINCH_TEST_DATABASE_URL` 额外测试 PostgreSQL，此地址只能指向本地可丢弃、名称以 `_test` 结尾的测试库。执行 `pnpm package:server` 在 `artifacts/` 生成 `jotfinch-server.tar.gz`，仅打包运行文件、迁移、示例和说明。
