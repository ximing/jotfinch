# Jotfinch for macOS

macOS 14 或更高版本，Intel 与 Apple Silicon。应用通过系统 AppKit、SQLite、钥匙串和 URLSession 实现，无外部 Swift 包依赖。

## 浏览、分类和编辑

窗口宽度可缩至 340 点。宽窗并排显示文件夹、备忘列表和正文，中等宽度保留列表与正文，窄窗一次显示一页。点击左上角按钮展开文件夹，点按钮或右侧遮罩即可收起。打开正文后点左上角返回或按 ⌘[。缩放过程中使用同一个编辑器，保留正文、光标及撤销记录。

<p>
  <img src="../../docs/screenshots/mac-narrow.png" width="260" alt="窄窗备忘列表">
  <img src="../../docs/screenshots/mac-drawer.png" width="260" alt="文件夹抽屉">
</p>

- 从“全部备忘”开始，左栏可查看已置顶、最近删除和各文件夹的数量。未分类的备忘收在“默认”。按 ⌘⇧N 或点侧栏底部的“新建文件夹”即可创建并进入空文件夹。
- 右键文件夹或点“编辑”后选铅笔可重命名。点正文上方的文件夹按钮或右键列表卡片可移动笔记。空文件夹只保存在当前账号的本机资料库里。重命名会更新本机已加载的未删除笔记，并照常排队同步。其他设备通过收到的笔记识别文件夹。
- 切到“待办”查看当前范围的清单项。点击圆圈切换完成状态，点击文字定位原文。未完成项排在前面，空白行保留在正文里。底部 ＋ 按当前标签新建备忘或待办。也可以按 ⌘N 新建备忘、⌘⌥N 新建待办、⌘F 搜索本机内容。
- 在编辑器选中文字按 ⌘B 加粗，⌘⇧L 切换核对清单。点击 Aa 调整段落、列表或字号。图片按钮支持 JPEG、PNG 和 WebP，单张不超过 10 MiB。图片和文字可独立补传。

## 桌面小组件和便签

- 点侧栏底部、“文件”菜单或右上角菜单的“添加桌面小组件”，也可按 ⌘⌥W。即使资料库为空也能添加。备忘页优先显示置顶和最近更新的笔记，待办页可直接勾选。点 ＋ 创建，点行打开原文。拖动顶部可移动，点省略号切换小型 3 行或中型 5 行，也可隐藏。
- 这是由 Jotfinch 在桌面层显示的原生交互面板。关闭主窗口后仍可使用。完全退出应用时面板消失，下次启动会为当前账号恢复。固定自签版本请从应用内添加，系统 WidgetKit 图库可能不接受自签扩展。
- 在正文底部点“贴到桌面”、右键列表卡片或按 ⌘⇧D 可单独贴出一篇可编辑的便签。拖动顶部移动，点叉号只取消桌面显示。侧栏“桌面便签”可新建、打开和移除便签。双击宽窗列表项目也可在独立窗口打开。

<p>
  <img src="../../docs/screenshots/mac-widget.png" width="280" alt="桌面小组件备忘页">
  <img src="../../docs/screenshots/mac-widget-tasks.png" width="280" alt="桌面小组件待办页">
</p>

## 账号与离线同步

- 点击左下角“统一登录”或按 ⌘,，默认在系统浏览器中登录 [Jotfinch](https://jotfinch.aimo.plus)。登录后，点账号名称可以切换账号或退出。服务地址支持 HTTPS 和本机回环调试地址。
- 旧版本和未登录时的内容始终留在本机空间，不会自动上传。登录后为每个服务及账号建立独立资料库，退出回到本机空间。重新登录原账号后恢复该账号的离线修改、图片和桌面便签。账号之间不共享发送队列。
- 原生认证使用 PKCE，应用只保存服务端签发的可撤销会话令牌，令牌放在登录钥匙串。离线退出会断开本机连接，若无法访问服务器，远端会话可能保持有效直至过期。
- 本地文件在 ~/Library/Application Support/Jotfinch，包含 SQLite 和图片缓存。数据库与图片未单独加密，请保护好 macOS 账号。

## 开发与验证

在本目录使用 Xcode 16 或更高版本的 Swift 工具链。

~~~sh
swift test
swift run
VERSION=0.3.0 BUILD_NUMBER=1 ./scripts/build-dmg.sh arm64
VERSION=0.3.0 BUILD_NUMBER=1 ./scripts/build-dmg.sh x86_64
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
