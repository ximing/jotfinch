import { fileURLToPath } from 'node:url'
import { randomUUID } from 'node:crypto'
import pg from 'pg'
import { drizzle } from 'drizzle-orm/node-postgres'
import { migrate } from 'drizzle-orm/node-postgres/migrator'
import { pgTable, uuid, bigint, jsonb, text, customType } from 'drizzle-orm/pg-core'
import { asc, eq, gt, and, lte } from 'drizzle-orm'
import { ApiError, resolve, type Note } from './model.js'
import { digest, encode, replay, pageSize, legacy, type Store } from './store.js'

const bytea = customType<{ data: Buffer }>({ dataType: () => 'bytea' })
const accounts = pgTable('accounts', {
  id: uuid().primaryKey(),
  issuer: text().notNull(),
  subject: text().notNull(),
  email: text().notNull(),
  name: text().notNull(),
  cursor: bigint({ mode: 'number' }).notNull().default(0),
})
const sessions = pgTable('sessions', {
  digest: text().primaryKey(),
  owner: uuid().notNull(),
  expires: bigint({ mode: 'number' }).notNull(),
})
const notes = pgTable('notes', {
  id: uuid().notNull(),
  owner: uuid().notNull(),
  cursor: bigint({ mode: 'number' }).notNull(),
  note: jsonb().$type<Note>().notNull(),
})
const receipts = pgTable('receipts', {
  id: uuid().notNull(),
  owner: uuid().notNull(),
  digest: text().notNull(),
  body: bytea().notNull(),
})
const userFields = { id: accounts.id, name: accounts.name, email: accounts.email }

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
    async account(identity) {
      const find = async () =>
        (
          await db
            .select(userFields)
            .from(accounts)
            .where(and(eq(accounts.issuer, identity.issuer), eq(accounts.subject, identity.subject)))
        )[0]
      const existing = await find()
      if (existing) return existing
      await db
        .insert(accounts)
        .values({ id: randomUUID(), ...identity })
        .onConflictDoNothing()
      const user = await find()
      if (!user) throw new ApiError(409, 'identity_conflict')
      return user
    },
    async createSession(digest, owner, expires) {
      await db.delete(sessions).where(lte(sessions.expires, Date.now()))
      await db.insert(sessions).values({ digest, owner, expires })
    },
    async session(digest) {
      return (
        await db
          .select(userFields)
          .from(sessions)
          .innerJoin(accounts, eq(accounts.id, sessions.owner))
          .where(and(eq(sessions.digest, digest), gt(sessions.expires, Date.now())))
      )[0]
    },
    async revoke(digest) {
      await db.delete(sessions).where(eq(sessions.digest, digest))
    },
    async cursor(owner = legacy.id) {
      return (await db.select({ cursor: accounts.cursor }).from(accounts).where(eq(accounts.id, owner)))[0]!
        .cursor
    },
    async page(since, owner = legacy.id) {
      return db
        .select({ note: notes.note, cursor: notes.cursor })
        .from(notes)
        .where(and(eq(notes.owner, owner), gt(notes.cursor, since)))
        .orderBy(asc(notes.cursor))
        .limit(pageSize + 1)
    },
    async save(op, owner = legacy.id) {
      const hash = digest(op)
      return db.transaction(async (tx) => {
        const [head] = await tx
          .select({ cursor: accounts.cursor })
          .from(accounts)
          .where(eq(accounts.id, owner))
          .for('update')
        const [prior] = await tx
          .select()
          .from(receipts)
          .where(and(eq(receipts.owner, owner), eq(receipts.id, op.opId)))
        if (prior) return replay(prior, hash)
        const [old] = await tx
          .select()
          .from(notes)
          .where(and(eq(notes.owner, owner), eq(notes.id, op.note.id)))
        const outcome = resolve(op, old?.note)
        const changed = outcome.error ? undefined : head!.cursor + 1
        if (changed) {
          await tx.update(accounts).set({ cursor: changed }).where(eq(accounts.id, owner))
          const row = { owner, id: op.note.id, cursor: changed, note: outcome.note }
          await tx
            .insert(notes)
            .values(row)
            .onConflictDoUpdate({ target: [notes.owner, notes.id], set: row })
        }
        await tx.insert(receipts).values({ owner, id: op.opId, digest: hash, body: encode(outcome) })
        return { outcome, changed }
      })
    },
    async close() {
      await pool.end()
    },
  }
}
