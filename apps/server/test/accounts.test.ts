import { test } from 'node:test'
import assert from 'node:assert/strict'
import { randomUUID, createHmac } from 'node:crypto'
import { mkdtempSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { DatabaseSync } from 'node:sqlite'
import { buildApp } from '../src/app.js'
import { configuration } from '../src/config.js'
import { sqlite, legacy, type Store } from '../src/store.js'
import { postgres } from '../src/postgres.js'
import { random } from '../src/oidc.js'
import type { Storage } from '../src/attachments.js'

const env = {
  NODE_ENV: 'production',
  PUBLIC_ORIGIN: 'https://notes.example.com',
  OIDC_REDIRECT_URI: 'https://notes.example.com/api/auth/oidc/callback',
  OIDC_CLIENT_ID: 'notes',
  OIDC_CLIENT_SECRET: random(),
  OIDC_AUDIENCE: 'notes-api',
  SESSION_SECRET: random(),
  OIDC_ISSUER: 'https://id.example.org/realms/test',
}

test('production requires complete OIDC with no shared key fallback', () => {
  assert.ok(configuration(env).oidc)
  assert.throws(() => configuration({ ...env, OIDC_AUDIENCE: '' }))
  assert.throws(() =>
    configuration({ ...env, OIDC_REDIRECT_URI: 'https://other.example.org/api/auth/oidc/callback' }),
  )
  assert.throws(() => configuration({ ...env, JOTFINCH_SYNC_KEY: random() }))
  assert.throws(() => configuration({ ...env, SESSION_SECRET: 'short' }))
})

function identity() {
  const subject = randomUUID()
  return { issuer: env.OIDC_ISSUER, subject, email: subject + '@example.org', name: 'Reader' }
}
function note() {
  return {
    id: randomUUID(),
    rev: 0,
    updatedAt: 0,
    pinned: false,
    folder: '',
    deleted: false,
    blocks: [
      {
        id: randomUUID(),
        type: 'title' as const,
        checked: false,
        runs: [{ text: 'a', bold: true, size: 'm' as const }],
      },
    ],
  }
}

async function exercise(db: Store) {
  const files = new Map<string, Buffer>()
  const storage: Storage = {
    async put(meta, bytes) {
      files.set(meta.id, bytes)
    },
    async get(name) {
      const bytes = files.get(name)
      if (!bytes) throw Object.assign(Error(), { name: 'NoSuchKey' })
      return { bytes, type: 'image/png' }
    },
    close() {},
  }
  const app = await buildApp(configuration(env), db, storage)
  try {
    const a = identity(),
      b = identity()
    const [u, v] = await Promise.all([db.account(a), db.account(b)])
    assert.notEqual(u.id, v.id)
    assert.notEqual(u.id, legacy.id)
    assert.equal((await db.account({ ...a, email: b.email })).id, u.id)
    await assert.rejects(db.account({ ...a, subject: randomUUID() }))
    const auth = async (owner: string) => {
      const token = random()
      const digest = createHmac('sha256', env.SESSION_SECRET).update(token).digest('hex')
      await db.createSession(digest, owner, Date.now() + 60000)
      return { authorization: 'Bearer ' + token }
    }
    const alice = await auth(u.id),
      bob = await auth(v.id)
    assert.equal((await app.inject({ url: '/api/auth/me', headers: alice })).json().user.id, u.id)
    assert.equal((await app.inject({ url: '/api/auth/me', headers: bob })).json().user.id, v.id)
    assert.equal(
      (await app.inject({ url: '/api/changes', headers: { ...bob, 'x-jotfinch-user': u.id } })).statusCode,
      401,
    )
    assert.equal((await app.inject({ url: '/api/events?owner=' + v.id, headers: alice })).statusCode, 401)
    assert.notEqual(
      (await app.inject({ url: '/api/session', method: 'POST', payload: { key: random() } })).statusCode,
      200,
    )
    const op = { opId: randomUUID(), note: note() }
    const write = { method: 'POST' as const, url: '/api/notes', payload: op }
    const first = await app.inject({ ...write, headers: alice })
    assert.equal(first.statusCode, 200)
    assert.deepEqual((await app.inject({ url: '/api/changes?since=0', headers: bob })).json(), {
      cursor: 0,
      more: false,
      notes: [],
    })
    const other = await app.inject({
      ...write,
      headers: bob,
      payload: { ...op, note: { ...op.note, folder: 'other' } },
    })
    assert.equal(other.statusCode, 200)
    assert.deepEqual((await app.inject({ ...write, headers: alice })).json(), first.json())
    assert.equal((await db.page(0, u.id))[0]!.note.folder, '')
    assert.equal((await db.page(0, v.id))[0]!.note.folder, 'other')
    await db.save({ opId: randomUUID(), note: note() }, v.id)
    assert.equal(await db.cursor(u.id), 1)
    assert.equal(await db.cursor(v.id), 2)
    const id = randomUUID(),
      body = Buffer.from('89504e470d0a1a0a', 'hex')
    const sign = async (headers: typeof alice, put = false) => {
      const response = await app.inject(
        put
          ? {
              url: '/api/attachments',
              headers,
              method: 'POST',
              payload: { id, size: body.length, contentType: 'image/png' },
            }
          : { url: '/api/attachments/' + id, headers },
      )
      return new URL(response.json().url).pathname
    }
    const put = await sign(alice, true)
    const upload = { url: put, method: 'PUT' as const, payload: body }
    assert.equal(
      (await app.inject({ ...upload, headers: { ...bob, 'content-type': 'image/png' } })).statusCode,
      403,
    )
    assert.equal((await app.inject({ ...upload, headers: { 'content-type': 'image/png' } })).statusCode, 200)
    assert.ok(files.has(u.id + '/' + id))
    assert.equal((await app.inject(await sign(bob))).statusCode, 404)
    const read = await sign(alice)
    assert.equal((await app.inject({ url: read, headers: bob })).statusCode, 403)
    assert.equal((await app.inject(read)).statusCode, 200)
    assert.equal(
      (await app.inject({ url: '/api/auth/logout', method: 'POST', headers: alice })).statusCode,
      200,
    )
    assert.equal((await app.inject(read)).statusCode, 403)
    assert.equal((await app.inject({ url: '/api/changes', headers: alice })).statusCode, 401)
    assert.equal((await app.inject({ url: '/api/changes', headers: bob })).statusCode, 200)
  } finally {
    await app.close()
  }
}

test('SQLite migrates v1 notes to a separate legacy workspace', async (t) => {
  const dir = mkdtempSync(join(tmpdir(), 'jotfinch-'))
  t.after(() => rmSync(dir, { recursive: true }))
  const file = join(dir, 'v1.sqlite'),
    old = new DatabaseSync(file)
  old.exec(
    'CREATE TABLE notes(id TEXT PRIMARY KEY,cursor INTEGER NOT NULL UNIQUE,body TEXT NOT NULL);CREATE TABLE receipts(id TEXT PRIMARY KEY,digest TEXT NOT NULL,body BLOB NOT NULL)',
  )
  const before = note()
  old.prepare('INSERT INTO notes VALUES(?,?,?)').run(before.id, 19, JSON.stringify(before))
  old.close()
  const db = sqlite(file)
  assert.equal(await db.cursor(legacy.id), 19)
  assert.deepEqual((await db.page(0, legacy.id))[0]!.note, before)
  const user = await db.account(identity())
  assert.equal(await db.cursor(user.id), 0)
  await db.close()
  await exercise(sqlite(file))
})
const url = process.env.JOTFINCH_TEST_DATABASE_URL
test(
  'PostgreSQL isolates identities, receipts, revisions, media and revocable sessions',
  { skip: !url },
  async () => {
    const target = new URL(url!)
    assert.ok(['127.0.0.1', 'localhost'].includes(target.hostname) && target.pathname.endsWith('_test'))
    await exercise(await postgres(url!))
  },
)
