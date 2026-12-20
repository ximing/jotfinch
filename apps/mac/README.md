# Jotfinch for macOS

macOS 14 或更高版本，Intel 与 Apple Silicon。应用通过系统 AppKit、SQLite、钥匙串和 URLSession 实现，无外部 Swift 包依赖。

## 使用

- ⌘N 新建，第一段默认为标题。⌘F 搜索本机内容。选中文字按 ⌘B 加粗。⌘⇧L 切换核对清单，点左侧圆圈勾选。
- 点击 Aa 调整段落、列表或字号。图片按钮支持 JPEG、PNG 和 WebP，单张不超过 10 MiB。图片和文字可独立补传。
- 双击列表项目可单独打开。⌘⇧D 或重叠方框按钮可以把一篇笔记贴到桌面。拖动便签顶部可移动，点叉号只取消桌面显示。便签可直接编辑和勾选，关闭主窗口会保留便签，退出应用后下次启动恢复。
- 点击左下角齿轮或 ⌘, 配置个人服务地址与密钥。使用 HTTPS，本机调试也可以走 localhost。首次连接会上传已有本机内容。一个本机资料库用于同一个人的一个服务，首次连接验证通过后绑定地址。断开同步保留本地数据。同步密钥保存在登录钥匙串。
- 本地文件在 ~/Library/Application Support/Jotfinch，包含 SQLite 和图片缓存。数据库与图片未单独加密，请保护好 macOS 账号。

## 开发与验证

在本目录使用 Xcode 16 或更高版本的 Swift 工具链。

~~~sh
swift test
swift run
VERSION=0.1.0 BUILD_NUMBER=1 ./scripts/build-dmg.sh arm64
VERSION=0.1.0 BUILD_NUMBER=1 ./scripts/build-dmg.sh x86_64
~~~

安装包在 dist 下。当前脚本生成本地 ad hoc 签名，未做 Developer ID 签名及 Apple 公证。

可选联调用例通过环境读取测试服务根地址 JF_TEST_SERVER 和临时密钥文件路径 JF_TEST_KEY_FILE。仅在独立测试实例使用。以下操作共享一份“周末购物清单”，可设置 JF_TEST_TITLE 隔离其他测试。create 建立基线，check 勾选鸡蛋，add 追加咖啡，verify 校验勾选、加粗牛奶与单项咖啡。其他端也可以参与其中的读写。

~~~sh
JF_TEST_ACTION=create swift test --filter IntegrationTests
JF_TEST_ACTION=check swift test --filter IntegrationTests
JF_TEST_ACTION=add swift test --filter IntegrationTests
JF_TEST_ACTION=verify swift test --filter IntegrationTests
~~~

运行 Release 可执行文件时附加 --benchmark-desktop，可用临时生成的 999 篇纯文字和 1 张 20 项清单测量仅桌面卡片常驻的离线资源占用。该模式不打开个人数据库。
