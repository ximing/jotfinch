# Jotfinch for Android

仅支持运行 64 位 Android 8.0 及以上系统的 ARM64 设备（`arm64-v8a`）。首次打开即可离线编辑。点右上角「统一登录」，在系统浏览器完成身份验证并返回 Jotfinch。默认使用 Jotfinch 线上服务，也可指定兼容的 HTTPS 服务根地址。登录后点右上角云图标查看账号、暂停同步、切换账号或退出。

首行默认标题，回车切换到正文。底栏可加粗、切换字号、插入清单与列表、导入不超过 10 MiB 的 JPEG、PNG、WebP 图片。长按列表项目可置顶、移动或放入最近删除。撤销与重做在当前编辑会话内可用。

## 本机空间与个人空间

- 未登录时写入独立的本机空间。升级前的 0.1.x 笔记、草稿和图片留在这里，不会随首次登录上传，旧版共享密钥不再使用。退出个人账号即可回到本机空间。
- 个人空间按服务地址和服务端返回的用户 ID 分开保存。切换后，旧账号的笔记、附件、进度和待传队列仍保留在应用私有目录，重新登录同一账号后再继续同步。
- 登录使用系统浏览器和 PKCE S256。应用检查回调路径、一次性状态和有效期，再用短时票据交换会话。服务端需支持 `/api/auth/oidc/start`、`/api/auth/native-exchange`、`/api/auth/me`、`/api/auth/logout` 和 `jotfinch://auth/callback`。应用不接收统一登录密码或身份提供方令牌。
- 会话过期后可以继续离线编辑，重新登录即可补传。退出时清除本机登录会话并尝试在服务端撤销，网络不可用时服务器会话可能要等到过期。

## 本机构建

使用 JDK 17、Android SDK 35、NDK 28.2.13676358、CMake 3.22.1 和仓库自带 Gradle Wrapper，在本目录运行以下命令。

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

真实登录联调另需隔离测试服务和临时账号。调试版允许 HTTP 回环地址，可用 ADB reverse 转发端口。正式版仅接受 HTTPS。

## 数据边界

Room 事务保存本地工作副本、服务端基线与冻结的发件记录。断线重试沿用相同操作 ID，上一批次的回执不能覆盖后续输入。同步失败时保留原始内容，无法自动合并时保留冲突副本。图片在单独队列传输，WorkManager 按网络可用条件补传。使用 Android Keystore 保护本地会话和临时登录参数。正文与附件存于应用私有目录，卸载或清除数据会删除尚未上传的本地内容。

前台只维持一条 SSE 连接，收到新游标后主动拉取，断流时回退到短轮询并按退避策略重连。HTTP 400、413 或 422 表示该次提交明确被拒绝，应用保留该篇笔记并显示修改提示，其余笔记继续同步。修正内容后会生成一条新操作。网络超时会重试原操作。
