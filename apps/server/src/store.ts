import { createHash, randomUUID } from 'node:crypto'
import { mkdirSync } from 'node:fs'
import { dirname } from 'node:path'
import { DatabaseSync } from 'node:sqlite'
import { gzipSync, gunzipSync } from 'node:zlib'
import { ApiError, resolve, type Note, type Operation, type Outcome } from './model.js'

export const pageSize = 100
// Include the envelope, separators and optional checkpoint in the byte budget.
// A single larger document travels alone so even old notes always make progress.
export const pageBytes = 2 * 1024 * 1024 - 1024
export const legacy = { id: '00000000-0000-4000-8000-000000000000', email: '', name: '个人空间' }
export type User = typeof legacy
export type Identity = { issuer: string; subject: string; email: string; name: string }
export type Entry = { cursor: number; note: Note; more: boolean }
export type Saved = { outcome: Outcome; changed?: number }
export interface Store {
  account(identity: Identity): Promise<User>
  createSession(hash: string, owner: string, expires: number): Promise<void>
  session(hash: string): Promise<User | undefined>
  revoke(hash: string): Promise<void>
  cursor(owner?: string): Promise<number>
  checkpoint(owner: string, cursor: number, issue?: boolean): Promise<string | undefined>
  page(since: number, owner?: string): Promise<Entry[]>
  save(op: Operation, owner?: string): Promise<Saved>
  waiting?(): number
  volume?(): Promise<{ notes: number; receipts: number; checkpoints: number }>
  close(): Promise<void>
}

// Zod parses every request in schema key order before it reaches the store.
export const digest = (op: Operation) => createHash('sha256').update(JSON.stringify(op)).digest('hex')
export const encode = (result: Outcome) => gzipSync(JSON.stringify(result), { level: 1 })
export function replay(receipt: { digest: string; body: Uint8Array }, hash: string): Saved {
  if (receipt.digest !== hash) throw new ApiError(422, 'operation_reused')
  return { outcome: JSON.parse(gunzipSync(receipt.body).toString()) }
}
function init(db: DatabaseSync) {
  db.exec('PRAGMA journal_mode=WAL; PRAGMA busy_timeout=5000; PRAGMA foreign_keys=ON; BEGIN IMMEDIATE')
  try {
    const prior = db.prepare("SELECT name FROM sqlite_master WHERE type='table' AND name='notes'").get()
    const migrate =
      prior &&
      !db
        .prepare('PRAGMA table_info(notes)')
        .all()
        .some((r) => r.name === 'owner')
    if (migrate)
      db.exec('ALTER TABLE notes RENAME TO prior_notes; ALTER TABLE receipts RENAME TO prior_receipts')
    db.exec(
      [
        'CREATE TABLE IF NOT EXISTS accounts(id TEXT PRIMARY KEY,issuer TEXT NOT NULL,subject TEXT NOT NULL,email TEXT NOT NULL,name TEXT NOT NULL,UNIQUE(issuer,subject),UNIQUE(issuer,email))',
        'CREATE TABLE IF NOT EXISTS sync_marks(owner TEXT NOT NULL REFERENCES accounts(id),cursor INTEGER NOT NULL,mark TEXT NOT NULL,PRIMARY KEY(owner,cursor))',
        'CREATE TABLE IF NOT EXISTS sessions(digest TEXT PRIMARY KEY,owner TEXT NOT NULL REFERENCES accounts(id),expires INTEGER NOT NULL)',
        'CREATE INDEX IF NOT EXISTS sessions_expiry ON sessions(expires)',
        'CREATE TABLE IF NOT EXISTS notes(owner TEXT NOT NULL REFERENCES accounts(id),id TEXT NOT NULL,cursor INTEGER NOT NULL,body TEXT NOT NULL,PRIMARY KEY(owner,id),UNIQUE(owner,cursor))',
        'CREATE TABLE IF NOT EXISTS receipts(owner TEXT NOT NULL REFERENCES accounts(id),id TEXT NOT NULL,digest TEXT NOT NULL,body BLOB NOT NULL,PRIMARY KEY(owner,id))',
      ].join(';'),
    )
    db.prepare('INSERT OR IGNORE INTO accounts VALUES(?,?,?,?,?)').run(
      legacy.id,
      'legacy',
      'local',
      legacy.email,
      legacy.name,
    )
    if (migrate) {
      db.prepare('INSERT INTO notes SELECT ?,id,cursor,body FROM prior_notes').run(legacy.id)
      db.prepare('INSERT INTO receipts SELECT ?,id,digest,body FROM prior_receipts').run(legacy.id)
      db.exec('DROP TABLE prior_notes; DROP TABLE prior_receipts')
    }
    db.exec('COMMIT')
  } catch (err) {
    db.exec('ROLLBACK')
    db.close()
    throw err
  }
}

export function sqlite(path: string): Store {
  if (path !== ':memory:') mkdirSync(dirname(path), { recursive: true, mode: 0o700 })
  const db = new DatabaseSync(path)
  init(db)
  const latest = db.prepare('SELECT coalesce(max(cursor),0) AS cursor FROM notes WHERE owner=?')
  const current = db.prepare('SELECT body FROM notes WHERE owner=? AND id=?')
  const findMark = db.prepare('SELECT mark FROM sync_marks WHERE owner=? AND cursor=?')
  const addMark = db.prepare('INSERT OR IGNORE INTO sync_marks VALUES(?,?,?)')
  // Size the candidates without materializing their bodies in Node.
  const read = db.prepare(`
    WITH candidates AS (
      SELECT cursor, length(CAST(body AS BLOB)) + 1 AS bytes FROM notes
      WHERE owner=? AND cursor>? ORDER BY cursor LIMIT ?
    ), sized AS (
      SELECT cursor, sum(bytes) OVER (ORDER BY cursor) AS total,
        row_number() OVER (ORDER BY cursor) AS idx, count(*) OVER () AS available
      FROM candidates
    )
    SELECT n.cursor,n.body,s.idx<s.available AS more
    FROM sized s JOIN notes n ON n.owner=? AND n.cursor=s.cursor
    WHERE s.idx=1 OR (s.idx<=? AND s.total<=?) ORDER BY s.cursor`)
  const receipt = db.prepare('SELECT digest,body FROM receipts WHERE owner=? AND id=?')
  const save = db.prepare(
    'INSERT INTO notes VALUES(?,?,?,?) ON CONFLICT(owner,id) DO UPDATE SET cursor=excluded.cursor,body=excluded.body',
  )
  const ack = db.prepare('INSERT INTO receipts VALUES(?,?,?,?)')
  const cursor = (owner: string) => Number(latest.get(owner)!.cursor)
  function commit(op: Operation, owner: string): Saved {
    const hash = digest(op)
    const prior = receipt.get(owner, op.opId)
    if (prior) return replay({ digest: String(prior.digest), body: prior.body as Uint8Array }, hash)
    const row = current.get(owner, op.note.id)
    const outcome = resolve(op, row && JSON.parse(String(row.body)))
    const changed = outcome.error ? undefined : cursor(owner) + 1
    if (changed) save.run(owner, op.note.id, changed, JSON.stringify(outcome.note))
    ack.run(owner, op.opId, hash, encode(outcome))
    return { outcome, changed }
  }
  const findUser = db.prepare('SELECT id,email,name FROM accounts WHERE issuer=? AND subject=?')
  const insertUser = db.prepare('INSERT OR IGNORE INTO accounts VALUES(?,?,?,?,?)')
  const findSession = db.prepare(
    'SELECT id,email,name FROM sessions JOIN accounts ON owner=id WHERE digest=? AND expires>?',
  )
  return {
    async account(person) {
      const { issuer, subject, email, name } = person
      const existing = findUser.get(issuer, subject)
      if (existing) return existing as User
      insertUser.run(randomUUID(), issuer, subject, email, name)
      const account = findUser.get(issuer, subject)
      if (!account) throw new ApiError(409, 'identity_conflict')
      return account as User
    },
    async createSession(hash, owner, expires) {
      db.prepare('DELETE FROM sessions WHERE expires<=?').run(Date.now())
      db.prepare('INSERT INTO sessions VALUES(?,?,?)').run(hash, owner, expires)
    },
    async session(hash) {
      return findSession.get(hash, Date.now()) as User | undefined
    },
    async revoke(hash) {
      db.prepare('DELETE FROM sessions WHERE digest=?').run(hash)
    },
    async cursor(owner = legacy.id) {
      return cursor(owner)
    },
    async checkpoint(owner, position, issue = false) {
      if (issue) addMark.run(owner, position, randomUUID())
      return findMark.get(owner, position)?.mark as string | undefined
    },
    async page(since, owner = legacy.id) {
      return read.all(owner, since, pageSize + 1, owner, pageSize, pageBytes).map((row) => ({
        more: Boolean(row.more),
        cursor: Number(row.cursor),
        note: JSON.parse(String(row.body)),
      }))
    },
    async save(op, owner = legacy.id) {
      db.exec('BEGIN IMMEDIATE')
      try {
        const result = commit(op, owner)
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
