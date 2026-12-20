# Jotfinch

轻量的个人备忘录，适用于 macOS、Android 和浏览器。断网时照常记录，联网后自动同步。一张清单可以贴在 Mac 桌面上，出门后用手机接着勾。

[打开网页版](https://jotfinch.aimo.plus) · [下载客户端](https://github.com/ximing/jotfinch/releases) · [同步协议](docs/protocol.md) · [验收场景](docs/acceptance.md)

![浏览器中的 Jotfinch 旅行笔记](docs/screenshots/web.png)

| Mac 主窗口 | 可在桌面直接编辑的便签 | Android |
| --- | --- | --- |
| <img src="docs/screenshots/mac.png" width="475" alt="Mac 三栏布局"> | <img src="docs/screenshots/desktop.png" width="195" alt="桌面清单"> | <img src="docs/screenshots/android.png" width="145" alt="安卓清单"> |

## 开始使用

直接新建笔记，第一行就是标题。支持加粗、字号、段落样式、列表、勾选和图片。笔记先写到当前设备。看到“已存本机”时，修改可能还没传给其他设备。

- **macOS 14 及以上** 选择对应芯片的 DMG。使用 ⌘⇧D 把常用笔记贴到桌面后可以关闭主窗口，退出应用后便签也会关闭。自 0.2.0 起，Mac 安装包使用 [Jotfinch 固定自签证书](apps/mac/README.md)，未经 Apple 公证。首次打开、升级或访问钥匙串时，系统仍可能要求授权。
- **Android 8.0 及以上，仅支持 arm64-v8a**。下载签名安装包 `Jotfinch-Android.apk` 前请确认设备系统支持 64 位 ARM 应用。已有正式签名版本可直接覆盖升级。后台同步由系统调度，打开应用也会检查未发送的内容。
- **Web** 默认使用 [jotfinch.aimo.plus](https://jotfinch.aimo.plus)，也可自托管。首次打开需联网，缓存完成后可离线编辑。清除网站数据会移除还没传到服务端的内容。

## 统一登录与同步

打开账号设置，选择“统一登录”。使用已有的 Aimo 账号，首次成功后会自动创建独立笔记空间。Mac、Android 与 Web 登录同一账号即可同步。应用内不开放注册。

退出 Jotfinch 只会撤销当前应用会话。在浏览器或 Android 中换号时，可以继续使用当前统一账号，也可以确认退出此浏览器中的 Aimo 统一登录。后者可能需要重新登录其他 Aimo 应用。

未登录也可以记笔记。未绑定的本机笔记独立保留，不会自动并入其他账号。退出或切换时，原账号未发送的修改留在原账号的本地空间。重新登录该账号后继续同步。共享电脑上请使用独立系统账号或浏览器配置，原始本机数据仍保留在磁盘。

自托管请查看[部署说明](apps/server/README.md)。服务端支持 SQLite 和 PostgreSQL，图片可接入 S3 兼容的私有存储。文字与清单可独立同步。请使用可信服务端，服务器能读取笔记内容。

## 技术结构

| 目录 | 用途 |
| --- | --- |
| [apps/mac](apps/mac) | Swift、AppKit、SQLite，主窗口和桌面便签共用一份数据 |
| [apps/android](apps/android) | Kotlin、原生视图、Room、WorkManager |
| [apps/web](apps/web) | TypeScript、ProseMirror、IndexedDB、Service Worker |
| [apps/server](apps/server) | Fastify、SQLite 或 PostgreSQL、S3 兼容附件服务 |

各端共享带稳定段落 ID 的笔记格式。离线修改持久化到本地发送队列，服务端按版本合并。两端改动同一段文字且无法安全合并时，保留可对照的副本。相同操作重发不会重复创建笔记。
