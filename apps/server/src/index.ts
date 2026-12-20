import { buildApp } from './app.js'
import { configuration } from './config.js'

process.umask(0o077)
try {
  const cfg = configuration(process.env)
  const app = await buildApp(cfg)
  const port = Number(process.env.PORT ?? 3031)
  const host = process.env.HOST || '127.0.0.1'
  await app.listen({ host, port })
  console.log('Jotfinch listening on port ' + port + ' (' + (cfg.databaseUrl ? 'PostgreSQL' : 'SQLite') + ')')
  for (const signal of ['SIGINT', 'SIGTERM'] as const) {
    process.once(signal, async () => {
      await app.close()
    })
  }
} catch {
  console.error('Jotfinch failed to start. Check JOTFINCH_SYNC_KEY, database, S3 and listening address.')
  process.exit(1)
}
