# Jotfinch 鸿蒙原生版

用 DevEco Studio 打开 `apps/harmony`。本工程以 [Android 0.4.2](../android/README.md) 为功能基线，采用 ArkTS、ArkUI 和 Stage 模型，目标设备为 HarmonyOS 6.0.2（API 22）及以上手机、折叠屏和平板。当前为开发者预览版，已在 MatePad 上完成调试签名和装机验证，尚未上架。

| 手机 | 展开后的双栏 |
| --- | --- |
| <img src="docs/phone.jpg" width="180" alt="手机备忘列表"> | <img src="docs/fold.jpg" width="485" alt="左侧列表和右侧编辑器"> |

[280 vp 小窗](docs/compact.jpg) · [320 vp 窄屏](docs/small.jpg) · [侧栏](docs/drawer.jpg) · [大屏三栏](docs/tablet.jpg) · [横向折痕](docs/tabletop.jpg) · [待办](docs/tasks.jpg) · [深色编辑器](docs/dark.jpg) · [长按菜单](docs/actions.jpg) · [版本历史](docs/history.jpg)

以上画面由 DevEco Previewer 使用合成笔记渲染。预览数据与注入代码只用于临时验证工程，安装包中没有示例账号和笔记。

## 使用

- **记录**　首次打开即可离线使用。点 ＋ 新建，第一行是标题，回车后接着写正文。底栏支持段落样式、三档字号、加粗、清单、项目符号、编号、图片和移动文件夹。点 ✓ 完成。顶部可撤销和重做。外接键盘支持 Ctrl+B 加粗、Ctrl+Z 撤销、Ctrl+Shift+Z 重做和 Ctrl+Enter 勾选当前清单项。
- **待办和搜索**　点「待办」查看清单，点圆圈更新原文，点文字定位。待办页的 ＋ 直接新增任务。搜索结果会高亮关键词，点开后定位到对应段落。
- **桌面卡片**　参考华为备忘录提供四款原生 ArkTS 万能卡片：备忘（2×2、2×4、4×4）、待办（2×2、2×4、4×4）、单篇便签（2×2、2×4、4×4）和速记（1×2、2×2）。支持桌面直接勾选待办、一键新建、长按「编辑卡片」切换文件夹或固定单篇便签、拖动调整尺寸、跟随系统浅色/深色模式，以及账号切换时严格隔离旧空间内容。可通过上滑/长按桌面图标或在应用「更多 → 桌面卡片」添加。
- **鸿蒙原生能力**　支持端侧离线图片识字（Core Vision Kit）并入本地搜索、大图预览原生 AI 识图、编辑器内纸质文档扫描（Vision Kit）、跨应用与中转站拖拽（UDMF 拖入文字/图片至编辑器或文件夹新建，及原图/文字拖出）、桌面图标长按快捷方式（新建备忘/新建待办/搜索），以及小艺意图与全局功能/内容搜索（Intents Kit）。
- **整理**　从左边缘右滑或点左上角打开文件夹。新建空文件夹，长按或点「编辑」改名。右滑卡片置顶，左滑移入「最近删除」，可从侧栏恢复。长按卡片可进入多选移动。「更多」里可选择跟随系统、浅色或深色。
- **图片**　点编辑器底栏图片按钮，从图库或[文件选择器](https://developer.huawei.com/consumer/cn/doc/harmonyOS-guides/select-user-file/)选择，应用请求每次最多 500 张，可分批添加。支持 JPEG、PNG、WebP，单张不超过 10 MiB 和 6400 万像素。点开图片可双击或双指缩放、复制或另存原图。
- **接收分享**　从其他应用分享文字、链接或多张图片，按文件夹新建或追加到已有备忘。确认前不会写入。默认仅存本机，只有选择个人空间才会进入该账号。导入可取消，任一图片不合格会整批回退。换号后需要重新分享。目标已被移动或删除时会提示重新选择。
- **找回与导出**　长按卡片或打开编辑器的「更多」查看版本历史。每个账号每篇最多 20 个本机版本，显示保存时间。连续输入按一分钟合并，删除、移除图片、多字替换和恢复前单独保留快照。恢复正文不改变当前文件夹和置顶状态。可导出单篇或全部未删除备忘，ZIP 包含 Markdown 和去重的原图。缺图时请先等待同步。
- **账号与同步**　从列表右上角「更多」进入统一登录，默认服务为 https://jotfinch.aimo.plus 。支持自托管 HTTPS 服务、暂停、手动同步、重新登录、换号和退出。换号先退出当前账号，取消登录也会留在本机空间。本机内容不会自动上传，原账号未发送的修改保留到重新登录。卸载应用前请先同步或导出。

## 折叠和分屏

按窗口可用尺寸布局。小于 660 vp 用单栏，660 vp 起并排显示列表和正文，1040 vp 起增加常驻分类栏。窗口高度不足时新建按钮移到顶栏。调整宽度时保持同一编辑器、当前选择和搜索状态。重开时按原空间恢复分类、抽屉、多选、搜索词、列表位置、已保存备忘的光标和滚动位置。切换账号会清空上次浏览位置。分享内容和文件授权地址不进入恢复记录。

[入口](entry/src/main/ets/entryability/EntryAbility.ets) 监听窗口、折叠状态和系统避让区变化，扣除窗口偏移、安全区和像素密度。[布局逻辑](entry/src/main/ets/pages/Library.ets) 在折痕两侧空间够用时避让竖向折痕，横向半折可上方浏览、下方编辑。未上报折痕或分屏后空间不足时回到按尺寸布局。参见华为[沉浸式窗口与避让区](https://developer.huawei.com/consumer/cn/doc/harmonyos-guides/immersive-window-feature)。

## 数据与平台接入

- 和 Android 共用[富文本格式与同步协议](../../docs/protocol.md)。现有服务端只识别两种原生登录流程，鸿蒙复用移动端的 `client=android`。系统浏览器登录采用 PKCE S256，[回调](https://developer.huawei.com/consumer/cn/doc/harmonyOS-guides/app-uri-config/) `jotfinch://auth/callback` 校验 state 与时效。会话和登录参数交给 Asset Store Kit。
- [本地事务](entry/src/main/ets/data/Journal.ets)维护工作副本、同步基线、冻结请求、游标、历史和[列表索引](entry/src/main/ets/data/LibraryIndex.ets)。服务地址和用户 ID 共同确定空间。列表使用 [LazyForEach](https://developer.huawei.com/consumer/cn/doc/harmonyos-references/ts-rendering-control-lazyforeach/) 每页读 48 条摘要，最多保留 5 页。首次升级分批补索引。勾选清单通过段落 ID 更新。
- [同步](entry/src/main/ets/data/Store.ets)在每次编辑时先保存本机，通常停止输入 400 毫秒后尝试发送，连续输入最长合并 2 秒。前台使用 SSE 接收变更提示，断线回退到轮询，网络恢复会触发重试。重试沿用原操作 ID，回执不会覆盖后续输入。冲突无法合并时保留两份内容，当前编辑器跟随本机副本。图片单独传输，失败不阻塞正文。
- 连续上传 8 篇后穿插增量拉取。单次上传遇到 5xx 可先处理后续笔记，两次失败后先拉取再重试。数据库恢复时按[检查点协议](../../docs/protocol.md)跨页核对，离线分歧保留副本。桌面卡片和小艺写入后独立尝试登记补传，后台调度仍由系统决定。
- 编辑器按滚动位置保留附近最多 12 张缩略图，预览长边上限 768 像素，最多同时解码 2 张。未加载图片使用占位，导入和下载异步写文件。
- 退到后台时尝试短时同步。登录且未暂停时注册有网络条件的[系统延迟任务](https://developer.huawei.com/consumer/cn/doc/harmonyos-references/js-apis-resourceschedule-workscheduler)。待传内容最早 15 秒后可调度重试，失败时延长至最多 15 分钟，另有 30 分钟周期任务。实际执行时间由系统决定，回到前台也会重试。如果回调只携带任务 ID，会从系统已登记的同名任务中核对账号空间，并再次检查当前登录与暂停状态。无法确认归属时跳过本次任务。
- [权限清单](entry/src/main/module.json5)仅声明联网、读取网络状态和隐私窗口。分享确认页使用[隐私窗口](https://developer.huawei.com/consumer/cn/doc/atomic-faqs/atomic-faq-0008/)，关闭后恢复原窗口状态。图片通过系统选择器或分享授权读取。分享声明的[图片数量](https://developer.huawei.com/consumer/cn/doc/harmonyOS-references/js-apis-bundlemanager-skill/)上限按单篇 20,000 个段落减去末尾空行计算。已有段落、文字和来源应用的限制会影响实际数量。

## 构建与验收

本地安装 DevEco Studio 与 HarmonyOS 6.0.2 SDK。无第三方运行时依赖。应用版本由 [AppScope/app.json5](AppScope/app.json5) 指定，为 0.4.2（403）。entry 的内部包版本按 Hvigor 校验规则独立使用 1.0.0。macOS 下从本目录执行，可通过 `DEVECO_HOME` 指定 DevEco 的 Contents 路径。

```sh
bash scripts/build.sh
BUILD_MODE=release bash scripts/build.sh
```

两种模式共用 `entry/build/default/outputs/default/`，每次以最后一次构建为准。这里生成的 `entry-default-unsigned.hap` 需要签名后才能安装。

### 应用图标

应用和入口 Ability 共用 `finch_launcher.json`，引用小雀前景和不透明底色两张 PNG。启动页使用前景 PNG，应用内插图保留 `finch.svg`。更新矢量图后，在本目录用 librsvg 的 `rsvg-convert` 执行 `bash scripts/render-icon.sh`，提交生成的两张 PNG。应用市场上传同一次生成的 `build/store/Jotfinch.png`。常规编译无需安装 librsvg。

### 真机签名

鸿蒙包名为 `plus.aimo.jotfinchos`。可在 DevEco Studio 的 Project Structure → Signing Configs 选择对应的签名配置。手动调试签名需要有效的[调试证书](https://developer.huawei.com/consumer/cn/doc/app/agc-help-add-debugcert-0000001914263178/)、[已登记的设备](https://developer.huawei.com/consumer/cn/doc/App/agc-help-add-device-0000001946142249/)和匹配应用及设备的[调试 Profile](https://developer.huawei.com/consumer/cn/doc/App/agc-help-debug-profile-0000002248181278/)。

也可以在 macOS 使用仓库内的 [签名脚本](scripts/sign-device.py)。把下列配置放入仓库外的 `~/.config/jotfinch/harmony/debug/config.json`，路径换成本机文件。脚本使用 ECC 签名、PEM 证书链和 PKCS#12 密钥库，密钥和密钥库使用同一口令。口令由单独的私有文件提供。配置、密钥库、口令文件和 Profile 仅允许本人读取（文件权限 600）。

```json
{
  "keyAlias": "<密钥别名>",
  "keystoreFile": "~/private/dev.p12",
  "passwordFile": "~/private/dev-password",
  "appCertFile": "~/private/dev-chain.cer",
  "profileFile": "~/private/jotfinch.p7b"
}
```

连接开发设备，在 `apps/harmony` 下执行以下命令。若同时连接了多台设备，给签名脚本加上 `--target <设备连接标识>`，并在后续 `hdc` 命令中指定同一设备。

```sh
bash scripts/build.sh
python3 scripts/sign-device.py
hdc install -r build/device/Jotfinch-0.4.2-debug-device.hap
hdc shell aa start -a EntryAbility -b plus.aimo.jotfinchos
```

脚本使用 DevEco 的 JBR 和 `hap-sign-tool`，核对包名、版本、Profile 签名及有效期、设备 UDID 和开发证书，再签名、验签并比对嵌入的 Profile。若 `hdc` 不在 PATH，可使用 DevEco 安装目录下的 `sdk/default/openharmony/toolchains/hdc`。输出在 Git 忽略的 `build/device/` 中。即便构建模式为 Release，调试 Profile 签名包也仅限获授权的设备，不用于分发或上架。

在仓库根目录使用 Node.js 22.19+ 和项目的 pnpm 版本运行以下命令。文件互通测试还会调用主机的 `zip` 和 `unzip`。

```sh
pnpm install --frozen-lockfile
pnpm --filter @jotfinch/server build
node --test apps/harmony/tests/*.test.mjs apps/harmony/tests/interop.mjs
python3 -B apps/harmony/tests/test_sign_device.py
```

### 2026-12-26 验收记录

在 MatePad 上用独立测试库完成交互、模拟账号与同步验收。退出后服务端撤销会话，平板上的任务数降为 0。清理测试库和临时文件后，先后安装原仓的 Debug 和 Release 包。两者使用同一个单设备调试 Profile。最终保留 Release 构建，系统回读版本 0.4.2（402）、`debug=false`、`appProvisionType=debug`。进程重启后仍为 0 条备忘、未登录、默认服务地址、跟随系统外观。

| 隔离库内恢复正文并保留置顶 | 清理后交付包冷启动 |
| --- | --- |
| <img src="docs/matepad-restored.png" width="480" alt="MatePad 历史恢复后的三栏布局"> | <img src="docs/matepad-final.png" width="480" alt="MatePad 上普通 Release 构建的空白本机空间"> |

以上两张为真机截图，已裁去系统状态栏。

| 项目 | 覆盖范围 |
| --- | --- |
| DevEco 6.0.2.130 | Debug 和 Release 编译、HAP 结构和清单检查通过。设备调试签名已验签。短时后台任务能力因设备而异，代码在调用前检查支持情况 |
| 真机交互 | MatePad 11.5" S 灵动款，HarmonyOS 6.1（API 24），横屏 2800 × 1840。三栏冷启动、软键盘避让、编辑、清单、撤销与重做、进程重启恢复、勾选、置顶、文件夹、批量移动、搜索、历史恢复、回收与恢复、外观主题通过。测试数据使用独立数据库，正常安装包不含测试入口 |
| 真机同步 | 在同一台平板上使用两个独立 RDB 库，USB 连接本机 Fastify 和内存对象存储。离线重启保留待发正文和原图，联网后核对两端富文本、SSE 通知、双向勾选、并发段落合并和原图字节。原生 ZIP 解压得到两篇 Markdown 和一份去重的 JPEG，原图内容一致。仅测试时把保存位置指定到应用沙箱 |
| 系统选择器 | 在普通 Release 包中从空白编辑器分别打开图库和文件选择器，确认系统扩展已启动。取消后回到编辑器，没有报错或新增空备忘。未读取个人文件 |
| 真机分享 | 在隔离测试包中用 ShareKit 创建带标题的链接并显式投递给本应用。取消不新增记录。默认保存后只出现在本机列表，往返切换个人空间和本机时，勾选、上传提示、文件夹和目标列表一起更新。明确选择个人空间再追加时，服务端收到一次写入。尚未覆盖第三方应用授权的图片 |
| 真机登录 | 用华为浏览器、本机服务和模拟身份提供方，验证回到应用、票据兑换、进程重启后保留会话、暂停和恢复补传、退出和换号。本机备忘不会自动上传。换号时浏览器可能拦截最后一次重定向，需配套部署[服务端返回页](../server/src/choice.ts)，本次仅在本机验证 |
| 后台补传 | 退到后台的短时同步通过。平板实际登记了 30 分钟周期任务和单次重试。有待发内容时，用系统调试命令触发周期任务，核对三条写入回执和随后拉取的变更。未测试系统在日常功耗限制下的自动执行间隔 |
| 服务端与网页 | 原仓 `pnpm typecheck`、`pnpm build` 通过。使用本机临时 PostgreSQL 16.16 和原有 SQLite 用例，`pnpm test` 通过 15 项服务端和 25 项网页测试，无跳过。包含账号隔离、会话撤销、并发写入和移动端登录回调 |
| 6 项签名单测 | 覆盖证书与设备匹配、过期和签名异常、包名和版本检查、口令传递与文件权限。无需真实证书 |
| 58 项回归 | Node 22.22.1 和 26.7.0 通过。运行 ArkTS 逻辑，系统接口由测试适配器替代。使用共享富文本样本，覆盖格式、历史、账号、图片、分享、ZIP 组织、分栏和折痕。另检查 2,048 篇备忘的索引迁移和 500 项清单的增量更新 |
| 本地互通 | 上述测试中的 interop.mjs 用 Fastify 内存请求连接现有服务端。最多三份独立 SQLite 数据库，验证回执丢失重试、错误会话、加粗和清单合并、删除冲突、附件中断期间的正文同步及恢复后的原图字节。使用服务端格式校验器核对 20,000 段和单段 10,000 个文本片段上限的冲突副本。使用模拟身份提供方跑通移动登录、一次性票据和退出撤销 |
| 文件互通 | 用两张合成截图验证复制缓存、另存、导出和解压后的原图字节与 Markdown 链接。系统选择器和剪贴板使用测试适配器，压缩和解压使用主机工具 |
| 原生预览 | 在 360 vp 窗口用 RichEditor 插入中文，再切到 800、1160 和 360 vp。编辑器只挂载一次，笔记 ID 和插入内容保留。280 和 320 vp 下核对八个工具，模拟按键检查四组快捷键，重载后核对光标、列表和正文偏移。折痕由预览工程模拟 |

### 仍需实机场景覆盖

1. 在独立测试账号上验证线上身份提供方的登录与换号、系统在日常使用中的自动调度和多台实物设备间的同步。
2. 保持中文输入法与光标，展开、旋转、半折、分屏并收起，核对安全区、键盘、列表滚动位置、光标与正文。
3. 从图库和浏览器实际分享多张图片，测试拒绝授权、原图复制、系统保存位置和 ZIP 导出。对照[跨端验收场景](../../docs/acceptance.md)验证真实设备间同步。
