# Jotfinch sync server

A single-user sync service for Mac, Android and Web. Each instance has one private sync key. All clients connected to the same instance share the same notebooks. The server can read the contents. Use separate instances, keys, databases and buckets for development and production.

## Start from a release

Use Node.js 22.19+ and pnpm 10.30.3. From the directory containing the downloaded archive run

```sh
tar -xzf jotfinch-server.tar.gz
pnpm install --prod --frozen-lockfile --filter @jotfinch/server
cd apps/server
cp .env.example .env
chmod 600 .env
```

For a new deployment, generate a unique random key locally with `openssl rand -hex 32` and set `JOTFINCH_SYNC_KEY` in the protected environment file. The key must be 16–512 printable non-space ASCII characters. Keep the file out of source control. To start after configuration, run

```sh
node --env-file=.env dist/index.js
```

The service listens at `127.0.0.1:3031` by default. Check `GET /health`. Native clients use the service origin and key. The Web app exchanges the key for a signed HttpOnly session cookie valid for 30 days. Rotating the key invalidates previous cookies. Log out on shared devices and clear local data when appropriate.

## Operations

- For production set `NODE_ENV=production` and **set PUBLIC_ORIGIN to the public HTTPS origin**, including any non-default port and without a trailing slash. Terminate TLS at the reverse proxy. Forward the original Host header, disable buffering for `/api/events` and allow idle connections beyond 20 seconds. Limit failed logins at the proxy, allow request bodies up to 10 MiB, and suppress logs for `/api/media/*` because the path contains a temporary capability. Restrict direct access to the backend port.
- Extract the separate Web release into a folder containing `index.html` and set `WEB_ROOT` to that absolute directory before startup. The default in a source checkout is `apps/web/dist`. Serve the service and app at the same origin. Serve the application at the domain root. Set a distinct origin per instance to isolate browser data.
- Without `DATABASE_URL` SQLite is used. Mount a persistent directory and set `SQLITE_PATH` to a file within it. Use a consistent SQLite backup that includes committed WAL changes. With `DATABASE_URL` point the service at an isolated PostgreSQL database. The application role needs privileges to apply Drizzle migrations, including creating the migration tracking schema. Back up before upgrades. Run `node --env-file=.env dist/migrate.js` to apply migrations in advance. Startup also applies pending migrations. Switching databases does not transfer existing notes.
- Set all five S3 variables shown in `.env.example` to enable private JPEG, PNG and WebP images up to 10 MiB each. Grant read and write on the selected bucket's `attachments/` prefix only. Use HTTPS outside the local machine. Leave `S3_BUCKET` unset for text-only operation. The server issues five-minute, method-specific same-origin URLs and checks byte counts and image signatures. Clients must request a fresh URL after expiry or restart. The bucket does not require a browser CORS policy. Keep one service process per instance because the ticket cache and event stream are in memory.
- Deletions are recoverable flags. This preview retains deleted notes, compressed operation receipts, and uploaded objects indefinitely to support retries. Include them in backups, monitor disk use and avoid putting sensitive data into a shared installation.

## From source

At the workspace root use `pnpm install --frozen-lockfile`, `pnpm build`, `pnpm test` and `pnpm typecheck`. Export the server settings before `pnpm dev`. An optional integration test uses `JOTFINCH_TEST_DATABASE_URL`. Point it only at a disposable, empty local PostgreSQL database ending in `_test`. The release command `pnpm package:server` creates `artifacts/jotfinch-server.tar.gz` from a fixed list of runtime files. No live configuration or user data is included.
