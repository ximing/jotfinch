# Jotfinch 0.2 同步协议

每个实例可承载多个独立的个人空间。账号的稳定身份由 OIDC issuer 和 sub 共同确定，服务端为每个本地账号分配独立 UUID。原生客户端在自己的本地库记录编辑，Web 在当前站点的 IndexedDB 记录编辑。用户配置同步后，增量拉取与持久化发送队列使三端收敛。服务端能读取笔记，部署者需要保护数据库、附件和日志。

## 数据模型

- 笔记有稳定的 `id`、服务端版本 `rev`、Unix 毫秒 `updatedAt`、文件夹名称 `folder`（空串表示未分类）、`pinned`、`deleted` 以及有序段落 `blocks`。新笔记的 `rev` 为 0。
- 每个段落有稳定的 `id`、`type`、`checked` 和 `runs`。类型为 `text`、`title`、`heading`、`bullet`、`ordered`、`check`、`image`。图片额外包含 `attachmentId`。每项清单单独占一个段落。标题由首个非空行派生。
- 文本片段含不跨行的 `text`、布尔值 `bold`、语义字号 `size`（s、m、l）。空段落的 `runs` 为空数组。所有标识符均用小写 UUID v4。编辑段落要保持其 ID，新建和拆分出的新段落获得新 ID。

## 传输约定

使用 HTTPS，在本机测试时可以使用回环地址。原生请求使用可撤销的 Bearer 应用会话，Web 使用同源 HttpOnly 会话 Cookie。客户端不保留身份提供方原始令牌或对象存储凭据。

统一登录使用授权码、S256 PKCE、state 与 nonce。服务端按 issuer 发现签名公钥，验证签名、过期时间、身份令牌与访问令牌的各自 audience、双方 subject 和 nonce。首次登录可创建本地空间。已有邮箱与另一 subject 冲突时拒绝自动绑定。

Web 从 `/api/auth/oidc/start` 开始登录。原生系统浏览器在此路径追加 `client=android` 或 `client=mac`、`challenge` 和 `state`。客户端生成 32 字节随机 verifier 并用无填充 base64url 表示，challenge 为 verifier 文本的 SHA-256 再编码成 base64url。state 是至少 24 字节随机值的 base64url 表示。切换账号时追加 `switch=1`。原生回调只返回到 `jotfinch://auth/callback`，携带原始 state 以及 code 或 error。客户端核对 scheme、host、路径和 state，再在 60 秒内将一次性 code 与原始 verifier、client 交换为本应用的会话。此流程不会替换同一浏览器的网页会话。

Web 和 Android 换号时先展示确认页。继续使用当前统一账号会发起普通登录。明确选择退出统一登录后，服务端将浏览器引导至 issuer 公布的 `end_session_endpoint`，通过已登记的 `/api/auth/oidc/signed-out` 回调接续登录。选择和注销各有独立的短期一次性 state，分别绑定到当前浏览器的 HttpOnly、SameSite=Lax Cookie。原生 challenge 与客户端 state 始终保存在服务端登录事务中。Mac 换号使用临时浏览器会话和 `prompt=login`，不退出共享的统一登录。

服务端通过已验证的会话确定所有权。客户端只可额外指定当前预期的 `X-Jotfinch-User`，事件流使用 `owner` 查询参数，账号不一致时返回 401。每个账号独立维护笔记、游标、操作回执、变更事件与附件。网页将本机草稿与各账号的 IndexedDB、上传队列和界面状态分别保存。

| HTTP 方法和路径 | 用途 |
| --- | --- |
| GET /health | 存活检查 |
| GET /ready | 检查数据库读操作，失败返回 503 |
| GET /api/auth/oidc/status | 统一登录是否启用 |
| GET /api/auth/oidc/start | 发起统一登录 |
| POST /api/auth/oidc/choose | 提交当前账号或退出统一登录的选择 |
| GET /api/auth/oidc/signed-out | 校验注销回调，接续新的认证 |
| GET /api/auth/oidc/callback | 校验授权响应并重定向到网页或固定应用回调 |
| POST /api/auth/native-exchange | 验证 code、verifier、client，签发应用会话并返回用户资料 |
| GET /api/auth/me | 返回 user，包含应用用户 id、email 和 name |
| POST /api/auth/logout | 撤销当前应用会话并清理对应浏览器 Cookie |
| GET /api/changes?since=0 | 以连续游标获取变更。响应含 cursor、notes、more，含已删除笔记 |
| POST /api/notes | 提交 opId、当前 note 和上次确认的 base，新建时省略 base。成功响应含服务端确认的 note |
| GET /api/events | SSE 变更提醒，仅含游标，数据从 changes 接口获取 |
| POST /api/attachments | 提交图片的 id、contentType、字节数 size，取得临时 PUT 地址 |
| GET /api/attachments/:id | 取得图片的临时 GET 地址 |

推送时发送发生变更的整篇笔记。一个请求在重试时保持相同的 opId 和载荷。收到确认时只确认已经发送的内容，期间的新输入继续保留。只有本机应用一整页增量后，才能推进同步游标。通知或单条写入的响应都不能替代这个游标。

服务端按版本进行条件写入。版本不一致时，根据共同基线合并互不影响的段落及字段，例如一台设备勾选而另一台修改文字。不同设备同时追加段落时保留稳定顺序。无法安全合并返回 HTTP 409 和服务端最新版。客户端保留原件，并把尚未确认的本地内容作为新笔记存入队列。任何冲突都不应静默抹去用户输入。

图片通过短时限、限定方法的同源临时地址传输。临时地址、授权码、票据、令牌均属于敏感信息，部署时关闭对应的代理路径日志或脱敏。图片与文字独立传输，客户端应在连接恢复后补传未完成的内容。

## 大小和分页

服务端按紧凑 JSON 的 UTF-8 字节数限制单篇保存结果为 4 MiB。每篇最多 20,000 段，每段最多 10,000 个文本片段。单篇超限返回 413，自动合并才会超限时返回 409。为兼容同时提交 note 与 base 的客户端，笔记写入请求上限为 8 MiB 加 64 KiB。鸿蒙组装请求时若两份合计超过 4 MiB，会省略 base，保留 rev 和完整 note。版本落后且缺少基线时按冲突处理。

每次拉取最多 100 篇，目标响应上限为 2 MiB，预留 1 KiB 给响应结构。超过单页预算的第一篇单独返回。收到少于 100 篇也要按 `more` 继续拉取，直到最后一页。

## 识别数据库恢复

支持此扩展的客户端在拉取和写入时带上 `X-Jotfinch-Sync`。值为已提交的游标、一个冒号及该页的 checkpoint。初始值为 `0:`。升级时若只有非零游标，例如 42，先发 `42:`。拉取时该游标必须与 since 相同。

- 服务端按账号、游标持久保存已颁发的随机标记。拉取响应增加 checkpoint 和 reset。客户端将它们与该页内容和游标一同提交。写入回执不能推进游标。
- 非零游标的标记缺失或与数据库不符时，写入返回 412 并且不应用该操作。拉取则从 0 开始，首个响应带 `reset=true`。即使恢复后的新历史已经再次使用原来的游标，这一检查仍有效。
- 鸿蒙先暂停上传，逐页核对原件，保留基线未变的待发请求，分歧的本地编辑另存副本。重扫进度可跨重启恢复，只有最后一页提交后才把服务端缺失的原件按新建排队。已经越过的新版如果遇到旧回执重放，优先使用新版。
- 旧客户端不发送该头，沿用原来的响应和同步方式。旧服务端忽略此头。只有两端都启用扩展且客户端已有检查点时，才能据此识别历史回退。附件仍需独立备份。
