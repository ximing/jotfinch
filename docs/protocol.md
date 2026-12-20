# Jotfinch 同步协议 v1

一个实例服务一个个人空间。原生客户端在自己的本地库记录编辑，Web 在当前站点的 IndexedDB 记录编辑。用户配置同步后，增量拉取与持久化发送队列使三端收敛。服务端能读取笔记，部署者需要保护数据库、附件和日志。

## 数据模型

- 笔记有稳定的 `id`、服务端版本 `rev`、Unix 毫秒 `updatedAt`、文件夹名称 `folder`（空串表示未分类）、`pinned`、`deleted` 以及有序段落 `blocks`。新笔记的 `rev` 为 0。
- 每个段落有稳定的 `id`、`type`、`checked` 和 `runs`。类型为 `text`、`title`、`heading`、`bullet`、`ordered`、`check`、`image`。图片额外包含 `attachmentId`。每项清单单独占一个段落。标题由首个非空行派生。
- 文本片段含不跨行的 `text`、布尔值 `bold`、语义字号 `size`（s、m、l）。空段落的 `runs` 为空数组。所有标识符均用小写 UUID v4。编辑段落要保持其 ID，新建和拆分出的新段落获得新 ID。

## 传输约定

使用 HTTPS，在本机测试时可以使用回环地址。原生请求发送 Bearer 同步密钥，Web 通过同源会话 Cookie 认证。客户端不持有对象存储凭据。

| HTTP 方法和路径 | 用途 |
| --- | --- |
| GET /health | 存活检查 |
| POST /api/session | 提交 key，验证后设置 HttpOnly 会话 Cookie |
| DELETE /api/session | 清除当前会话 Cookie |
| GET /api/changes?since=0 | 以连续游标获取变更。响应含 cursor、notes、more，含已删除笔记 |
| POST /api/notes | 提交 opId、当前 note 和上次确认的 base，新建时省略 base。成功响应含服务端确认的 note |
| GET /api/events | SSE 变更提醒，仅含游标，数据从 changes 接口获取 |
| POST /api/attachments | 提交图片的 id、contentType、字节数 size，取得临时 PUT 地址 |
| GET /api/attachments/:id | 取得图片的临时 GET 地址 |

推送时发送发生变更的整篇笔记。一个请求在重试时保持相同的 opId 和载荷。收到确认时只确认已经发送的内容，期间的新输入继续保留。只有本机应用一整页增量后，才能推进同步游标。通知或单条写入的响应都不能替代这个游标。

服务端按版本进行条件写入。版本不一致时，根据共同基线合并互不影响的段落及字段，例如一台设备勾选而另一台修改文字。不同设备同时追加段落时保留稳定顺序。无法安全合并返回 HTTP 409 和服务端最新版。客户端保留原件，并把尚未确认的本地内容作为新笔记存入队列。任何冲突都不应静默抹去用户输入。

图片通过短时限、限定方法的同源临时地址传输。地址和同步密钥都属于敏感信息，部署时关闭对应的代理路径日志或脱敏。图片与文字独立传输，客户端应在连接恢复后补传未完成的内容。
