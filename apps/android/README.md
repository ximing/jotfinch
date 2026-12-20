# Jotfinch for Android

仅支持运行 64 位 Android 8.0 及以上系统的 ARM64 设备（`arm64-v8a`）。首次打开即可离线编辑，跟随系统切换浅色和深色。点右上角四点菜单里的「统一登录」，在系统浏览器完成身份验证。登录后通过同一菜单中的「账号与同步」查看当前状态、暂停同步、切换账号或退出。默认使用 Jotfinch 线上服务，也可指定兼容的 HTTPS 服务根地址。

<p>
  <img src="../../docs/screenshots/android-light.png" alt="备忘列表与搜索" width="260">
  <img src="../../docs/screenshots/android-drawer.png" alt="文件夹侧栏" width="260">
</p>

## 备忘、待办和文件夹

- 点底部中央的「＋」新建备忘。首行是标题，回车切换到正文。底栏支持加粗、三档字号、清单、有序和无序列表，以及不超过 10 MiB 的 JPEG、PNG、WebP 图片。当前编辑会话支持撤销与重做。
- 从左侧边缘右滑或点左上角打开侧栏。可查看全部备忘、已置顶、最近删除，以及按名称分色的文件夹。点击遮罩、向左滑动或返回即可收起。
- 在侧栏底部创建空文件夹，长按文件夹或点「编辑」重命名。长按备忘卡片可移动、置顶或放到最近删除。打开笔记后也可以从底栏移动。
- 点顶部「待办」查看清单项。勾选会更新原备忘中的对应段落，点文字可定位到原文。在待办页点「＋」可直接新增一条带有清单项的备忘。

## 图片、分享与整理

- 点开正文中的图片可双击或双指缩放。点「复制」将临时图片链接交给系统剪贴板，点「另存为」选择文件位置，保存的都是原图。
- 在相册、聊天应用或浏览器的系统分享菜单里选择 Jotfinch，可保存文字、链接以及单张或多张图片。单图支持 PNG、JPEG 和 WebP，最大 10 MiB、6400 万像素。来源应用需要提供可读取的内容链接。任意一张图片无效都会中止整次导入。
- 在分享确认页选择「仅存本机」或当前登录的账号，可按文件夹新建备忘，也可追加到已有备忘。确认前不会保存，选择账号后会按该账号的设置同步。若确认前账号已切换，需重新分享。
- 右滑卡片置顶或取消置顶，左滑移至最近删除。要批量移动时，长按一条备忘选「多选移动」，勾选后点底部「移动」。搜索会突出命中文字，打开备忘跳到对应段落。
- 备忘的「更多」菜单中有「版本历史」，每篇保留最近 20 个本机版本。连续输入按一分钟合并，移除图片、多字替换、删除备忘和恢复等操作前会另存快照。恢复正文保留当前文件夹和置顶状态，恢复结果可照常同步。
- 选择「导出 Markdown 和图片」可保存单篇，列表右上角可导出全部未删除备忘。ZIP 仅包含 Markdown 和 `images/` 原图。若本机缺少原图，补齐后再试。

## 本机空间与个人空间

- 未登录时写入独立的本机空间。升级前的 0.1.x 笔记、草稿和图片留在这里，不会随首次登录上传，旧版共享密钥不再使用。退出个人账号即可回到本机空间。
- 个人空间按服务地址和服务端返回的用户 ID 分开保存。切换后，旧账号的笔记、附件、进度和待传队列仍保留在应用私有目录，重新登录同一账号后再继续同步。
- 登录使用系统浏览器和 PKCE S256。应用检查回调路径、一次性状态和有效期，再用短时票据交换会话。服务端需支持 `/api/auth/oidc/start`、`/api/auth/native-exchange`、`/api/auth/me`、`/api/auth/logout` 和 `jotfinch://auth/callback`。应用不接收统一登录密码或身份提供方令牌。
- 会话过期后可以继续离线编辑，重新登录即可补传。退出时清除本机登录会话并尝试在服务端撤销，网络不可用时服务器会话可能要等到过期。

未分类的备忘显示在「默认」中。文件夹名随备忘同步，重命名会修改该账号下未删除的成员并排队同步。空文件夹仅在当前设备和当前账号保留。待办为本机数据库里的清单索引，版本升级会保留旧备忘、待发记录和同步进度。

## 本机构建

使用 JDK 17、Android SDK 35、NDK 28.2.13676358、CMake 3.22.1 和仓库自带 Gradle Wrapper，在本目录运行以下命令。JVM 单测从仓库的 [公共富文本样本](../../docs/fixtures/rich-note.json) 加载测试数据，该样本不会进入应用包。

```sh
sdkmanager "platforms;android-35" "build-tools;35.0.0" "ndk;28.2.13676358" "cmake;3.22.1"
./gradlew :app:testDebugUnitTest :app:assembleDebug :app:assembleRelease
```

- 测试 APK 位于 `app/build/outputs/apk/debug/app-debug.apk`，应用 ID 为 `plus.aimo.jotfinch.debug`。
- 发布应用 ID 为 `plus.aimo.jotfinch`。未配置签名时生成 `app/build/outputs/apk/release/app-release-unsigned.apk`。
- 签名作业在环境中传入 `ANDROID_KEYSTORE_PATH`、`ANDROID_KEYSTORE_PASSWORD`、`ANDROID_KEY_ALIAS` 和 `ANDROID_KEY_PASSWORD`。签名成功后文件为 `app/build/outputs/apk/release/app-release.apk`。通过 `VERSION_CODE`、`VERSION_NAME` 指定发布版本。私钥与真实配置不得加入仓库。

## 架构验收

APK 仅含未压缩的 `lib/arm64-v8a/libjotfinch_arch.so`。CMake 和 C 编译器检查目标架构与指针宽度，应用启动时验证 64 位运行环境并加载该库，JNI 进入点检查宿主架构。仅提供 ARM32 系统的设备和 x86 模拟器不能运行。发布构建使用上述 NDK 版本。其他已安装的 NDK r28 可通过本地 Gradle 参数 `-PjotfinchNdkVersion=版本号` 显式选择。

```sh
apk=app/build/outputs/apk/release/app-release-unsigned.apk
tools="$ANDROID_HOME/build-tools/35.0.0"
"$tools/aapt" dump badging "$apk" | grep '^native-code:'
"$tools/zipalign" -c -P 16 -v 4 "$apk"
unzip -l "$apk" 'lib/*'
```

签名后再次检查最终 APK。要求唯一 ABI 为 `arm64-v8a`，库的 ELF 头为 64 位 AArch64，所有 LOAD 段对齐 16 KiB 且 APK 对齐校验通过。

## 真机测试

选用独立的测试安装和空的同步配置。仪表测试会在调试包内新建一条含当前时间的合成清单。下列命令中的 `ANDROID_SERIAL` 为目标设备编号。

```sh
./gradlew :app:assembleDebug :app:assembleDebugAndroidTest
adb -s "$ANDROID_SERIAL" install -r app/build/outputs/apk/debug/app-debug.apk
adb -s "$ANDROID_SERIAL" install -r -t app/build/outputs/apk/androidTest/debug/app-debug-androidTest.apk
adb -s "$ANDROID_SERIAL" shell am instrument -w plus.aimo.jotfinch.debug.test/plus.aimo.jotfinch.DeviceTests
```

输出 `result=passed` 表示新建、清单、加粗、勾选、落盘和重新打开通过。在已登出的独立调试包中可用以下命令验证两个模拟账号的数据库、图片、待发队列、游标和会话过期隔离。仪表测试自带仅绑定回环地址的临时服务，使用随机测试身份。

```sh
adb -s "$ANDROID_SERIAL" shell am instrument -w -e mode accounts plus.aimo.jotfinch.debug.test/plus.aimo.jotfinch.DeviceTests
```

同一调试包还可使用独立的本地模拟账号验证侧栏手势、新建和重命名空文件夹、移动备忘、搜索、勾选和新增待办、数据库迁移以及大字体布局。Android 12 及以上同时检查亮暗主题。可选参数 `-e screenshots yes` 在调试包私有目录保存合成数据的应用窗口截图。

```sh
adb -s "$ANDROID_SERIAL" shell am instrument -w -e mode library plus.aimo.jotfinch.debug.test/plus.aimo.jotfinch.DeviceTests
```

以下回归使用两张合成图片、两个独立应用身份和本机模拟账号，检查内容链接授权、分享页确认、账号切换、保留另一窗口的离线修改、原图字节、图片缩放、历史还原、手势移动、搜索定位和 ZIP 导出。复制测试仅检查用于剪贴板的私有内容链接，另存测试使用指定的测试目标，不改动系统剪贴板或访问个人相册。

```sh
adb -s "$ANDROID_SERIAL" shell am instrument -w -e mode features plus.aimo.jotfinch.debug.test/plus.aimo.jotfinch.DeviceTests
```

真实登录联调另需隔离测试服务和临时账号。调试版允许 HTTP 回环地址，可用 ADB reverse 转发端口。正式版仅接受 HTTPS。

## 数据边界

Room 事务保存本地工作副本、服务端基线与冻结的发件记录。断线重试沿用相同操作 ID，上一批次的回执不能覆盖后续输入。同步失败时保留原始内容，无法自动合并时保留冲突副本。图片在单独队列传输，WorkManager 按网络可用条件补传。使用 Android Keystore 保护本地会话和临时登录参数。正文与附件存于应用私有目录，卸载或清除数据会删除尚未上传的本地内容。

前台只维持一条 SSE 连接，收到新游标后主动拉取，断流时回退到短轮询并按退避策略重连。HTTP 400、413 或 422 表示该次提交明确被拒绝，应用保留该篇笔记并显示修改提示，其余笔记继续同步。修正内容后会生成一条新操作。网络超时会重试原操作。
