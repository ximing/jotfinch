# macOS WidgetKit 开发扩展

发行包的桌面小组件由主应用内的 [DesktopWidget](../Sources/Jotfinch/DesktopWidget.swift) 提供。在 Jotfinch 的「文件」菜单或侧栏选择「添加桌面小组件」。它可以显示当前空间的标题、摘要和待办，关闭主窗口后继续工作，退出应用时关闭。

此目录是独立的 WidgetKit 快捷操作组件。支持小型和中型，提供新建备忘、新建清单和打开列表。时间线是静态的，扩展不读取数据库、网络、钥匙串或账号资料，也不申请 App Group。宿主只处理白名单中的三个固定链接。

## 验证构建

在 `apps/mac` 运行下列命令。两个架构分别产生 `.build/widgets/<架构>/JotfinchWidget.appex`。

```sh
./scripts/build-widget.sh arm64
./scripts/build-widget.sh x86_64
swift test --filter Widget
```

脚本校验架构、扩展入口、签名结构和沙盒权限。这里的临时签名仅用于构建验证。Release 仍使用原有固定证书签署主程序，不分发此扩展。

## 系统图库验证

在 macOS 15.8.3 上测试固定自签方案时，独立测试宿主从临时目录、用户应用目录和系统应用目录启动后，PlugInKit 均识别了扩展，但系统服务 `chronod` 清除了描述信息。无法确认组件在系统图库可添加。不要为此改变系统信任或隐私设置。

后续若使用 Apple 开发者签名发行，需要完成下列工作，并在目标系统复验。

1. 使用获授权的团队，在 Xcode 中配置宿主和 Widget Extension 目标。扩展标识以宿主包名为前缀，保持两个目标的版本号和架构一致。扩展开启 App Sandbox，在扩展目标中加入本目录的 Swift 文件与 `Sources/Jotfinch/WidgetBridge.swift`。
2. 使用同一团队的签名身份，先签署扩展，将其嵌入宿主的 `Contents/PlugIns`，再签署宿主。保留扩展的沙盒权限。直接发布版本按 Apple 的 Developer ID 与公证流程执行。本仓库的固定自签工作流只允许原有的发行载荷，不要在签名后向包内写入文件。
3. 在独立测试用户中安装并首次启动，确认系统图库能搜索、预览和添加两种尺寸。分别验证冷启动和前台时的新建、清单与打开列表，再检查切换账号后不会暴露上个账号的数据。仅凭 `codesign` 或 `pluginkit` 结果无法完成验收。

参考 Apple 的[创建 Widget 扩展](https://developer.apple.com/documentation/widgetkit/creating-a-widget-extension)、[从 Widget 打开应用](https://developer.apple.com/documentation/widgetkit/linking-to-specific-app-scenes-from-your-widget-or-live-activity)、[应用组授权](https://developer.apple.com/documentation/xcode/accessing-app-group-containers)和[直接分发 Mac 应用](https://developer.apple.com/documentation/xcode/distributing-your-app-for-beta-testing-and-releases)。
