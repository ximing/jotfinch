# Web

At the workspace root, run `pnpm install --frozen-lockfile` and `pnpm --filter @jotfinch/web dev`. The dev server proxies API requests to the local sync service at `http://127.0.0.1:3031` by default. Use `JOTFINCH_BACKEND` to override this address. Keep the server's public origin consistent with the browser origin.

Run `pnpm --filter @jotfinch/web build` and serve `dist` at the root of an HTTPS origin or localhost. Point the server's `WEB_ROOT` at the built directory. The production build caches its shell, including the editor, for offline use. If you use `vite preview` for integration, set `JOTFINCH_BACKEND` as in development.

Writing a note stores it in IndexedDB. Enable synchronization from Settings using the instance's private key. A signed HttpOnly cookie keeps the web session, and no sync key is stored in local storage. Other tabs wait for the current editor to close in browsers with Web Locks support. On shared machines, disconnect before clearing browser data. Never clear unsynced data. For a new server or user, use a separate browser profile or origin.
