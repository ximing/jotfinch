import { fileURLToPath } from 'node:url'
import pg from 'pg'
import { drizzle } from 'drizzle-orm/node-postgres'
import { migrate } from 'drizzle-orm/node-postgres/migrator'
import { pgTable, uuid, integer, bigint, jsonb, text, customType } from 'drizzle-orm/pg-core'
import { asc, eq, gt } from 'drizzle-orm'
import { resolve, type Note } from './model.js'
import { digest, encode, replay, pageSize, type Store } from './store.js'

const bytea = customType<{ data: Buffer }>({ dataType: () => 'bytea' })
const state = pgTable('sync_state', {
  id: integer().primaryKey(),
  cursor: bigint({ mode: 'number' }).notNull(),
})
const notes = pgTable('notes', {
  id: uuid().primaryKey(),
  cursor: bigint({ mode: 'number' }).notNull().unique(),
  note: jsonb().$type<Note>().notNull(),
})
const receipts = pgTable('receipts', {
  id: uuid().primaryKey(),
  digest: text().notNull(),
  body: bytea().notNull(),
})

export async function postgres(url: string): Promise<Store> {
  const pool = new pg.Pool({ connectionString: url, max: 5, connectionTimeoutMillis: 8000 })
  pool.on('error', () => console.error('PostgreSQL pool connection error'))
  const db = drizzle(pool)
  try {
    await migrate(db, { migrationsFolder: fileURLToPath(new URL('../migrations', import.meta.url)) })
  } catch (err) {
    await pool.end()
    throw err
  }
  return {
    async cursor() {
      return (await db.select().from(state).where(eq(state.id, 1)))[0]!.cursor
    },
    async page(since) {
      return db
        .select({ note: notes.note, cursor: notes.cursor })
        .from(notes)
        .where(gt(notes.cursor, since))
        .orderBy(asc(notes.cursor))
        .limit(pageSize + 1)
    },
    async save(op) {
      const hash = digest(op)
      return db.transaction(async (tx) => {
        // Serialize writes in publication order so readers cannot skip an uncommitted revision.
        const [head] = await tx.select().from(state).where(eq(state.id, 1)).for('update')
        const [prior] = await tx.select().from(receipts).where(eq(receipts.id, op.opId))
        if (prior) return replay(prior, hash)
        const [old] = await tx.select().from(notes).where(eq(notes.id, op.note.id))
        const outcome = resolve(op, old?.note)
        const changed = outcome.error ? undefined : head!.cursor + 1
        if (changed) {
          await tx.update(state).set({ cursor: changed }).where(eq(state.id, 1))
          const row = { id: op.note.id, cursor: changed, note: outcome.note }
          await tx.insert(notes).values(row).onConflictDoUpdate({ target: notes.id, set: row })
        }
        await tx.insert(receipts).values({ id: op.opId, digest: hash, body: encode(outcome) })
        return { outcome, changed }
      })
    },
    async close() {
      await pool.end()
    },
  }
}
