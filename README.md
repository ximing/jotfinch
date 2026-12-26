# Jotfinch

轻量的个人备忘录，适用于 macOS、Android 和浏览器，另有[鸿蒙原生预览版](apps/harmony/README.md)。断网时照常记录，联网后自动同步。一张清单可以贴在 Mac 桌面上，出门后用手机接着勾。

[打开网页版](https://jotfinch.aimo.plus) · [下载客户端](https://github.com/ximing/jotfinch/releases) · [同步协议](docs/protocol.md) · [验收场景](docs/acceptance.md)

## 备忘和待办

在 Mac、Android 和鸿蒙上切到「待办」，可直接查看笔记里的清单项。勾选后，原文中的对应项目也会更新。在 Android 和鸿蒙上拉开侧边栏，用文件夹整理笔记，把常用项置顶。在 Mac 上，点侧栏「文件夹」旁的 ＋ 或按 ⌘⇧N 新建文件夹。窗口缩窄时，可以收起侧栏，专注当前笔记。

| Mac 主窗口 | Android |
| --- | --- |
| <img src="docs/screenshots/mac.png" width="630" alt="Mac 分类、列表和编辑器"> | <img src="docs/screenshots/android-light.png" width="175" alt="Android 浅色界面"> |

[Mac 深色外观](docs/screenshots/mac-dark.png) · [Mac 窄窗](docs/screenshots/mac-narrow.png) · [Mac 文件夹](docs/screenshots/mac-drawer.png) · [Android 侧边栏](docs/screenshots/android-drawer.png)

## 从图片、链接开始记录

- **Mac** 在 Finder 复制一张或多张图片，到正文按 ⌘V。截图也能直接粘贴。把文件拖入正文会在落点插入，拖到列表或侧栏中的文件夹可新建图文备忘。双击图片或选中后按空格预览，右键可复制原图、另存为，也可以把图片拖回 Finder。应用在本机识别图片中的中英文，供搜索使用。识别索引留在这台 Mac 上。
- **Android** 在相册、浏览器或聊天应用中点「分享」，选择 Jotfinch。确认保存位置、文件夹和目标备忘后，可以新建或追加文字、链接和图片。默认仅存本机，选中当前登录的账号后才按该账号的设置同步。点正文中的图片可缩放、复制或另存为。
- **鸿蒙** 可从图库或系统文件选择器插图，也可接收文字、链接和多张图片。分享默认仅存本机。折叠屏展开后可同时查看列表和正文，平板宽窗口增加常驻分类栏。[手机与折叠屏预览](apps/harmony/README.md)
- **Web** 支持向正文粘贴或拖入多张图片，拖到列表或文件夹可新建备忘。可预览、复制或下载原图。浏览器未授予剪贴板权限时可使用下载。

在 Mac 的「文件」菜单选择「速记窗口」即可随手记。点侧栏底部的「设置」或按 ⌘, 打开设置窗口，在「速记」中启用全局快捷键，就能从其他应用唤起速记。默认组合为 ⌃⌥⌘J，可自行更改。使用时需保持 Jotfinch 运行。

## 整理、找回与导出

搜索结果会高亮命中的文字，打开后可定位到原文。各端都支持多选移动备忘。在 Mac 上可直接把卡片拖到文件夹。在 Android 和鸿蒙上，右滑卡片可置顶或取消置顶，左滑移入「最近删除」，误删后可从侧栏恢复。

每篇备忘最多保留 20 个本机历史版本，按账号隔离。连续输入会合并记录。恢复前会保留当前内容，恢复后的正文按正常流程同步。历史版本只保存在发生编辑的设备上。

| 客户端 | 导出方式 |
| --- | --- |
| Mac | 右键导出单篇或所选备忘。在「设置」中或按 ⌘⇧E 可导出全部备忘，包含 Markdown 和 `images/` 原图目录 |
| Android、鸿蒙 | 从备忘菜单导出单篇，或从列表右上角导出全部未删除备忘，保存为 ZIP |
| Web | 导出当前备忘，无图时为 Markdown，有图时为含原图的 ZIP |

导出前请等待所有图片下载完成。缺少原图时应用会提示，补齐后再试。导出的文字和图片可以直接阅读，分享前请留意其中的个人信息。

## 把备忘放到 Mac 桌面

在「设置」中打开「显示桌面小组件」，也可从「文件」菜单添加或按 ⌘⌥W。拖动黄色标题栏可以移动位置。切换「备忘」或「待办」，点一行回到原文，点圆圈勾选，点 + 新建。右上角的「…」可选择小型（三行）、中型（五行）或隐藏。组件默认关闭，启用状态、尺寸和位置按账号分别保留。

| 置顶与最近备忘 | 待办 | 可直接编辑的单篇便签 |
| --- | --- | --- |
| <img src="docs/screenshots/mac-widget.png" width="240" alt="桌面备忘小组件"> | <img src="docs/screenshots/mac-widget-tasks.png" width="240" alt="可勾选的桌面待办"> | <img src="docs/screenshots/desktop.png" width="230" alt="单篇桌面便签"> |

想把一篇笔记单独贴到桌面，打开它并按 ⌘⇧D。在「设置」的「桌面便签」一行点「管理」，可新建、打开或移除便签。关闭主窗口后，小组件和便签继续运行。退出应用时关闭，下次启动时恢复。

**自签版从 Jotfinch 内添加小组件。** 当前版本不支持从 macOS 系统小组件图库添加。独立 [WidgetKit 开发扩展](apps/mac/Widget/README.md) 及其构建验证保留在源码中。

## 开始使用

直接新建笔记，第一行就是标题。支持加粗、字号、段落样式、列表、勾选和图片。笔记先写到当前设备。看到“已存本机”时，修改可能还没传给其他设备。

- [**macOS 14 及以上**](apps/mac/README.md) 选择对应芯片的 DMG。Mac 安装包使用 [Jotfinch 固定自签证书](apps/mac/README.md)，未经 Apple 公证。首次打开、升级或访问钥匙串时，系统仍可能要求授权。
- [**Android 8.0 及以上，仅支持 arm64-v8a**](apps/android/README.md)。下载签名安装包 `Jotfinch-Android.apk` 前请确认设备系统支持 64 位 ARM 应用。已有正式签名版本可直接覆盖升级。后台同步由系统调度，打开应用也会检查未发送的内容。
- [**HarmonyOS 6.0.2 及以上**](apps/harmony/README.md) 原生预览版，支持手机、折叠屏和平板。已在 MatePad 上验证调试签名。用 DevEco Studio 打开 `apps/harmony`，或按[真机签名说明](apps/harmony/README.md#真机签名)构建。
- **Web** 默认使用 [jotfinch.aimo.plus](https://jotfinch.aimo.plus)，也可自托管。首次打开需联网，缓存完成后可离线编辑。清除网站数据会移除还没传到服务端的内容。

![浏览器中的 Jotfinch 旅行笔记](docs/screenshots/web.png)

## 统一登录与同步

打开账号设置，选择「统一登录」。Mac 用户可在「设置」的「账号与同步」中登录，登录后点「管理账号」切换账号或退出。使用已有的 Aimo 账号，首次成功后会自动创建独立笔记空间。Mac、Android、鸿蒙与 Web 登录同一账号即可同步。应用内不开放注册。

退出 Jotfinch 只会撤销当前应用会话。在浏览器、Android 或鸿蒙中换号时，可以继续使用当前统一账号，也可以确认退出此浏览器中的 Aimo 统一登录。后者可能需要重新登录其他 Aimo 应用。

未登录也可以记笔记。未绑定的本机笔记独立保留，不会自动并入其他账号。退出或切换时，原账号未发送的修改留在原账号的本地空间。重新登录该账号后继续同步。共享电脑上请使用独立系统账号或浏览器配置，原始本机数据仍保留在磁盘。

自托管请查看[部署说明](apps/server/README.md)。服务端支持 SQLite 和 PostgreSQL，图片可接入 S3 兼容的私有存储。文字与清单可独立同步。请使用可信服务端，服务器能读取笔记内容。

## 技术结构

| 目录 | 用途 |
| --- | --- |
| [apps/mac](apps/mac) | Swift、AppKit、SQLite，主窗口、桌面小组件和便签共用本地资料库 |
| [apps/android](apps/android) | Kotlin、原生视图、Room、WorkManager |
| [apps/harmony](apps/harmony) | ArkTS、ArkUI、关系型数据库、WorkScheduler |
| [apps/web](apps/web) | TypeScript、ProseMirror、IndexedDB、Service Worker |
| [apps/server](apps/server) | Fastify、SQLite 或 PostgreSQL、S3 兼容附件服务 |

各客户端与服务端用[同一份富文本样本](docs/fixtures/rich-note.json)检查笔记格式。离线修改持久化到本地发送队列，服务端按版本合并。两端改动同一段文字且无法安全合并时，保留可对照的副本。相同操作重发不会重复创建笔记。
