# Jotfinch

轻量的个人备忘录，适用于 macOS、Android 和浏览器。断网时照常记录，联网后自动同步。一张清单可以贴在 Mac 桌面上，出门后用手机接着勾。

[下载预览版](https://github.com/ximing/jotfinch/releases) · [同步协议](docs/protocol.md) · [验收场景](docs/acceptance.md)

![浏览器中的 Jotfinch 旅行笔记](docs/screenshots/web.png)

| Mac 主窗口 | 可在桌面直接编辑的便签 | Android |
| --- | --- | --- |
| <img src="docs/screenshots/mac.png" width="475" alt="Mac 三栏布局"> | <img src="docs/screenshots/desktop.png" width="195" alt="桌面清单"> | <img src="docs/screenshots/android.png" width="145" alt="安卓清单"> |

## 开始使用

直接新建笔记，第一行就是标题。支持加粗、字号、段落样式、列表、勾选和图片。笔记先写到当前设备。看到“已存本机”时，修改可能还没传给其他设备。

- **macOS 14 及以上** 选择对应芯片的 DMG。使用 ⌘⇧D 把常用笔记贴到桌面后可以关闭主窗口，退出应用后便签也会关闭。预览版使用 ad hoc 签名，未经 Apple 公证。
- **Android 8.0 及以上，仅支持 arm64-v8a**。从 v0.1.1 起，下载签名安装包 `Jotfinch-Android.apk` 前请确认设备系统支持 64 位 ARM 应用。已有正式签名版本可直接覆盖升级。后台同步由系统调度，打开应用也会检查未发送的内容。
- **Web** 使用自托管实例的网页。首次打开需联网，缓存完成后可离线编辑。清除网站数据会移除还没传到服务端的内容。

## 同步到自己的设备

一个服务实例对应一个人的笔记库。先按照[服务端说明](apps/server/README.md)部署服务，将 Web 包解压到静态文件目录，配置同源 HTTPS 和专用随机同步密钥。原生客户端填写该实例的根地址及密钥，浏览器在同一站点连接。项目不提供公共托管账号。

服务默认使用 SQLite，也可接入独立 PostgreSQL 数据库。图片依赖私有 S3 兼容存储，文字与清单可独立使用。不要将同步密钥、数据库密码或对象存储凭据提交到仓库。服务端可以读取笔记，适用于可信的自托管环境。共享同一个密钥的人都能读写这个空间。

## 技术结构

| 目录 | 用途 |
| --- | --- |
| [apps/mac](apps/mac) | Swift、AppKit、SQLite，主窗口和桌面便签共用一份数据 |
| [apps/android](apps/android) | Kotlin、原生视图、Room、WorkManager |
| [apps/web](apps/web) | TypeScript、ProseMirror、IndexedDB、Service Worker |
| [apps/server](apps/server) | Fastify、SQLite 或 PostgreSQL、S3 兼容附件服务 |

各端共享带稳定段落 ID 的笔记格式。离线修改持久化到本地发送队列，服务端按版本合并。两端改动同一段文字且无法安全合并时，保留可对照的副本。相同操作重发不会重复创建笔记。
