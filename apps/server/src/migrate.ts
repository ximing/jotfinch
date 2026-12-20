import { postgres } from './postgres.js'
if (!process.env.DATABASE_URL) throw new Error('DATABASE_URL required')
try {
  await (await postgres(process.env.DATABASE_URL)).close()
} catch {
  console.error('Migration failed. Check PostgreSQL access and migration state.')
  process.exitCode = 1
}
