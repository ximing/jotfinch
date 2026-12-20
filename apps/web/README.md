# Jotfinch Web

使用浏览器访问部署的同源站点。首次在线加载完成后，编辑器、应用外壳和已读取的笔记可离线使用。网页关闭后无法保证同步，下次打开时继续处理。

在左下角选择“统一登录”。窄屏请点列表底部的登录入口。每个应用账号有独立的本机 IndexedDB，未登录的草稿另外保存，不自动上传。退出会隐藏该账号的笔记，不会删除未发送内容。若退出时断网，网页将在恢复网络后补做会话撤销。公用设备应使用独立浏览器配置。不要清除仍有未同步内容的网站数据。

在仓库根目录执行 `pnpm install --frozen-lockfile` 和 `pnpm --filter @jotfinch/web build`，将生成的 `apps/web/dist` 提供给[服务端](../server/README.md)的 `WEB_ROOT`。本机联调可使用 `pnpm --filter @jotfinch/web dev`，默认代理到 `http://127.0.0.1:3031`，可通过 `JOTFINCH_BACKEND` 调整。统一登录的回调必须与浏览器实际访问的地址完全一致。验证离线使用时需要生产构建和 HTTPS 或 localhost。

编辑使用 ProseMirror，支持 Web Locks 的浏览器中同一站点仅一个标签页持有编辑权。第二页会等待第一屏关闭。应用外壳缓存不包含 API 响应、会话或图片。
