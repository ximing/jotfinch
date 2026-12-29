# Jotfinch for macOS

macOS 14 或更高版本，Intel 与 Apple Silicon。应用通过系统 AppKit、SQLite、钥匙串和 URLSession 实现，无外部 Swift 包依赖。

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="../../docs/screenshots/mac-dark.png">
  <img src="../../docs/screenshots/mac.png" width="100%" alt="Jotfinch 主窗口，文件夹、备忘列表和编辑器并排显示">
</picture>

## 浏览、分类和编辑

点小雀标志右侧的外观按钮，可在跟随系统、浅色和深色之间切换。旁边的按钮可以收起侧栏。窗口宽度可缩至 340 点。宽窗并排显示文件夹、备忘列表和正文，中等宽度保留列表与正文，窄窗一次显示一页。点击左上角按钮展开文件夹，点按钮或右侧遮罩即可收起。打开正文后点左上角返回或按 ⌘[。缩放过程中使用同一个编辑器，保留正文、光标及撤销记录。

<p>
  <img src="../../docs/screenshots/mac-narrow.png" width="260" alt="窄窗备忘列表">
  <img src="../../docs/screenshots/mac-drawer.png" width="260" alt="文件夹抽屉">
  <img src="../../docs/screenshots/mac-editor.png" width="229" alt="窄窗里的编辑工具栏">
</p>

- 从“全部备忘”开始，左栏可查看已置顶、最近删除和各文件夹的数量。未分类的备忘收在“默认”。点侧栏“文件夹”标题旁的 ＋ 或按 ⌘⇧N，即可创建并进入空文件夹。
- 右键文件夹或点“编辑”后选铅笔可重命名。点正文上方的文件夹按钮或右键列表卡片可移动笔记。空文件夹只保存在当前账号的本机资料库里。重命名会更新本机已加载的未删除笔记，并照常排队同步。其他设备通过收到的笔记识别文件夹。
- 切到“待办”查看当前范围的清单项。点击圆圈切换完成状态，点击文字定位原文。未完成项排在前面，空白行保留在正文里。底部 ＋ 按当前标签新建备忘或待办。也可以按 ⌘N 新建备忘、⌘⌥N 新建待办、⌘F 搜索本机内容。
- 在编辑器按 ⌘B 加粗，⌘⇧L 切换核对清单。点 Aa 调整段落或字号，也可以在工具栏直接切换列表、插图、撤销或重做。窄窗把编辑工具放在第二行。右上角四点菜单可查看历史版本或导出当前备忘。

![待办列表和原文并排显示](../../docs/screenshots/mac-tasks.png)

## 图片、搜索和批量整理

- 在 Finder 选中一张或多张本地图片后按 ⌘C，在正文按 ⌘V。也可以直接粘贴截图，或在工具栏点图片按钮多选文件。粘贴会替换当前选区。一次插入的多张图片可以一起撤销或重做。
- 把图片拖入正文会在鼠标指向的位置插入。拖到备忘列表会在当前分类下新建一篇，拖到左栏的具体文件夹会直接归入该文件夹。最近删除中的备忘只读。
- 双击图片或单击选中后按空格可放大预览。右键可复制原图或另存，也可把图片拖回 Finder。复制、另存和拖出时均使用备忘录实际保存的附件原件。
- 方向正常、单张不超过 10 MiB 的 PNG、JPEG、WebP 保留原文件内容。其他方向、较大图片以及 TIFF、HEIC、HEIF、BMP 会按需纠正方向，转换为长边最多 4096 像素、单张不超过 10 MiB 的 PNG 或 JPEG。单张输入超过 64 MiB 或 6400 万像素时无法导入。混入非图片文件会取消整批导入。离线仍可插图，联网后自动补传。
- 按 ⌘F 搜索正文和图片文字。Mac 会通过 Vision 在本机后台识别已下载的图片。首次识别可能需要等待，识别结果只留在当前账号的本机资料库。点击搜索结果会定位并高亮对应文字或图片。

[查看离线识图与原文定位示例（早期界面）](../../docs/screenshots/mac-ocr.png)

在备忘列表中拖动卡片到文件夹即可移动。按住 ⌘ 点击可逐条选择，按住 ⇧ 点击可连续选择。多选后可整组拖动、点“移动所选”，或右键选择移动、导出。首段为图片的卡片会显示本机缩略图。

![选择多篇备忘并移动](../../docs/screenshots/mac-multi.png)

## 设置

点侧栏底部的“设置”、选择“Jotfinch → 设置…”或按 ⌘, 打开独立窗口。这里可以管理账号和同步、导出全部备忘、调整桌面显示、设置登录 Mac 时自动启动和配置速记快捷键。开关即时生效，按 Esc 或 ⌘W 关闭窗口。

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="../../docs/screenshots/mac-settings-dark.png">
  <img src="../../docs/screenshots/mac-settings.png" width="516" alt="Jotfinch 设置">
</picture>

## 速记、历史版本和导出

- 在“设置”中点“打开速记”，或从“文件”菜单打开“速记窗口”。新内容立即保存到当前账号的默认文件夹。再次呼出时会回到现有速记窗口，按 Esc 关闭后可以开始新的一篇。
- 在“设置”的“速记”分组中开启“全局快捷键”。默认关闭，初始组合为 ⌃⌥⌘J，可以选择其他修饰键和字母或数字。启用后，即使主窗口关闭，运行中的 Jotfinch 仍可响应快捷键。快捷键通过系统非独占方式注册，无需辅助功能权限。如有冲突，请换一个组合。

<img src="../../docs/screenshots/mac-quick.png" width="450" alt="速记窗口">

- 点编辑器上方的历史图标或右键备忘卡片，选择“历史版本…”。每篇在当前账号的本机资料库最多保留最近 20 个版本。恢复前会保存当前内容，恢复后的备忘按通常方式同步。历史记录仅保存在这台 Mac 上。
- 通过历史图标或列表右键菜单可导出单篇，也可以多选后批量导出。在“设置”的“导出全部备忘”一行点“导出…”，可导出当前空间所有未删除的备忘。也可以从“文件”菜单导出或按 ⌘⇧E。在选定目录中会创建新文件夹，包含 Markdown 文件及其引用的 images 子目录。尚未下载的原图需要先联网补齐。

## 桌面小组件和便签

- 在“设置”中打开“显示桌面小组件”，也可从“文件”菜单添加或按 ⌘⌥W。即使资料库为空也能添加。备忘页优先显示置顶和最近更新的笔记，待办页可直接勾选。点 ＋ 创建，点行打开原文。拖动顶部可移动，点省略号切换小型 3 行或中型 5 行，也可隐藏。
- 这是由 Jotfinch 在桌面层显示的原生交互面板。关闭主窗口后仍可使用。完全退出应用时面板消失，下次启动会为当前账号恢复。固定自签版本请从应用内添加，系统 WidgetKit 图库可能不接受自签扩展。
- 在正文底部点“贴到桌面”、右键列表卡片或按 ⌘⇧D 可单独贴出一篇可编辑的便签。拖动顶部移动，点叉号只取消桌面显示。在“设置”的“桌面便签”一行点“管理”，可新建、打开或移除便签。双击宽窗列表项目也可在独立窗口打开。

<p>
  <img src="../../docs/screenshots/mac-widget.png" width="280" alt="桌面小组件备忘页">
  <img src="../../docs/screenshots/mac-widget-tasks.png" width="280" alt="桌面小组件待办页">
</p>

## 账号与离线同步

- 在“设置”的“账号与同步”中点“统一登录…”，默认在系统浏览器中登录 [Jotfinch](https://jotfinch.aimo.plus)。登录后点“管理账号…”可以切换账号或退出。服务地址支持 HTTPS 和本机回环调试地址。
- 旧版本和未登录时的内容始终留在本机空间，不会自动上传。登录后为每个服务及账号建立独立资料库，退出回到本机空间。重新登录原账号后恢复该账号的离线修改、图片和桌面便签。账号之间不共享发送队列。
- 原生认证使用 PKCE，应用只保存服务端签发的可撤销会话令牌，令牌放在登录钥匙串。离线退出会断开本机连接，若无法访问服务器，远端会话可能保持有效直至过期。
- 本地文件在 ~/Library/Application Support/Jotfinch，包含 SQLite 和图片缓存。数据库与图片未单独加密，请保护好 macOS 账号。

## 开发与验证

在本目录使用 Xcode 16 或更高版本的 Swift 工具链。

~~~sh
swift test
JF_TEST_VISION=1 swift test --filter VisionSmokeTests
swift run
VERSION=0.4.5 BUILD_NUMBER=405 ./scripts/build-dmg.sh arm64
VERSION=0.4.5 BUILD_NUMBER=405 ./scripts/build-dmg.sh x86_64
~~~

本地开发脚本生成 dist 下的临时签名开发包。正式安装包使用 Jotfinch 固定自签证书，未做 Developer ID 签名或 Apple 公证。首次打开、升级或访问钥匙串时，系统仍可能要求授权。正式代码签名证书的 SHA-256 指纹为 `c3aa0f3a354286f00aab33b9509b88f92ceb01f430cfd9fdda9f4c414ddddf1a`。

发布工作流在每个架构上分别编译代码，将二进制、图标与 Info.plist 传给独立的签名作业。签名作业只在来自主分支的版本标签触发，验证签名工具摘要、包身份、版本、架构及证书指纹。签名结束后恢复原钥匙串搜索列表并移除临时钥匙串。修改 scripts/sign.py 时需同步更新工作流中的工具摘要。

可选联调用例面向单用户测试实例，通过环境读取测试服务根地址 JF_TEST_SERVER 和临时密钥文件路径 JF_TEST_KEY_FILE。仅在独立测试实例使用。以下操作共享一份“周末购物清单”，可设置 JF_TEST_TITLE 隔离其他测试。create 建立基线，check 勾选鸡蛋，add 追加咖啡，verify 校验勾选、加粗牛奶与单项咖啡。其他端也可以参与其中的读写。

~~~sh
JF_TEST_ACTION=create swift test --filter IntegrationTests
JF_TEST_ACTION=check swift test --filter IntegrationTests
JF_TEST_ACTION=add swift test --filter IntegrationTests
JF_TEST_ACTION=verify swift test --filter IntegrationTests
~~~

运行 Release 可执行文件时附加 `--benchmark-desktop` 或 `--benchmark-widget`，分别测量仅单篇便签常驻或仅中型小组件备忘页常驻的离线资源占用。两个模式都会创建独立的临时库，生成 999 篇纯文字和 1 张 20 项清单，关闭主窗口后分别输出 `Desktop benchmark ready` 或 `Widget benchmark ready`。测试期间不会打开个人数据库或恢复个人窗口位置。
