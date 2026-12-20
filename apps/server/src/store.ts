import { createHash } from 'node:crypto'
import { mkdirSync } from 'node:fs'
import { dirname } from 'node:path'
import { DatabaseSync } from 'node:sqlite'
import { gzipSync, gunzipSync } from 'node:zlib'
import { ApiError, resolve, type Note, type Operation, type Outcome } from './model.js'

export const pageSize = 100
export type Entry = { cursor: number; note: Note }
export type Saved = { outcome: Outcome; changed?: number }
export interface Store {
  cursor(): Promise<number>
  page(since: number): Promise<Entry[]>
  save(op: Operation): Promise<Saved>
  close(): Promise<void>
}

// Zod parses every request in schema key order before it reaches the store.
export const digest = (op: Operation) => createHash('sha256').update(JSON.stringify(op)).digest('hex')
export const encode = (result: Outcome) => gzipSync(JSON.stringify(result), { level: 1 })
export function replay(receipt: { digest: string; body: Uint8Array }, hash: string): Saved {
  if (receipt.digest !== hash) throw new ApiError(422, 'operation_reused')
  return { outcome: JSON.parse(gunzipSync(receipt.body).toString()) }
}

export function sqlite(path: string): Store {
  if (path !== ':memory:') mkdirSync(dirname(path), { recursive: true, mode: 0o700 })
  const db = new DatabaseSync(path)
  db.exec(
    [
      'PRAGMA journal_mode = WAL',
      'PRAGMA busy_timeout = 5000',
      'CREATE TABLE IF NOT EXISTS notes(id TEXT PRIMARY KEY, cursor INTEGER NOT NULL UNIQUE, body TEXT NOT NULL)',
      'CREATE TABLE IF NOT EXISTS receipts(id TEXT PRIMARY KEY, digest TEXT NOT NULL, body BLOB NOT NULL)',
    ].join(';'),
  )
  const latest = db.prepare('SELECT coalesce(max(cursor),0) AS cursor FROM notes')
  const current = db.prepare('SELECT body FROM notes WHERE id=?')
  const read = db.prepare('SELECT cursor,body FROM notes WHERE cursor>? ORDER BY cursor LIMIT ?')
  const receipt = db.prepare('SELECT digest,body FROM receipts WHERE id=?')
  const save = db.prepare(
    'INSERT INTO notes VALUES(?,?,?) ON CONFLICT(id) DO UPDATE SET cursor=excluded.cursor,body=excluded.body',
  )
  const ack = db.prepare('INSERT INTO receipts VALUES(?,?,?)')
  const cursor = () => Number(latest.get()!.cursor)
  function commit(op: Operation): Saved {
    const hash = digest(op)
    const prior = receipt.get(op.opId)
    if (prior) return replay({ digest: String(prior.digest), body: prior.body as Uint8Array }, hash)
    const row = current.get(op.note.id)
    const outcome = resolve(op, row && JSON.parse(String(row.body)))
    const changed = outcome.error ? undefined : cursor() + 1
    if (changed) save.run(op.note.id, changed, JSON.stringify(outcome.note))
    ack.run(op.opId, hash, encode(outcome))
    return { outcome, changed }
  }
  return {
    async cursor() {
      return cursor()
    },
    async page(since) {
      return read.all(since, pageSize + 1).map((row) => ({
        cursor: Number(row.cursor),
        note: JSON.parse(String(row.body)),
      }))
    },
    async save(op) {
      db.exec('BEGIN IMMEDIATE')
      try {
        const result = commit(op)
        db.exec('COMMIT')
        return result
      } catch (err) {
        db.exec('ROLLBACK')
        throw err
      }
    },
    async close() {
      db.close()
    },
  }
}
