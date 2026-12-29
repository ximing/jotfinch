import { test } from 'node:test'
import assert from 'node:assert/strict'
import { randomBytes, randomUUID } from 'node:crypto'
import { mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { buildApp } from '../src/app.js'
import { configuration } from '../src/config.js'
import { postgres } from '../src/postgres.js'
import { sqlite, type Store } from '../src/store.js'
import type { Note } from '../src/model.js'
import type { Storage } from '../src/attachments.js'

const key = randomBytes(32).toString('hex')
const cfg = { key, sqlite: ':memory:' }
const headers = { authorization: 'Bearer ' + key }
const run = (text: string) => ({ text, bold: false, size: 'm' as const })
const item = (text: string) => ({
  id: randomUUID(),
  type: 'check' as const,
  checked: false,
  runs: [run(text)],
})
function create(): Note {
  return {
    id: randomUUID(),
    rev: 0,
    updatedAt: 0,
    folder: '',
    pinned: false,
    deleted: false,
    blocks: [item('鸡蛋🥚'), item('牛奶')],
  }
}
const op = (note: Note, base?: Note) => ({ opId: randomUUID(), note, base })
const post = (payload: object) => ({ url: '/api/notes', method: 'POST' as const, headers, payload })
const tmp = () => mkdtempSync(join(tmpdir(), 'jotfinch-'))

test('production rejects shared-key authentication', () => {
  assert.throws(() => configuration({}))
  assert.throws(() => configuration({ NODE_ENV: 'production', JOTFINCH_SYNC_KEY: key }))
  assert.throws(() =>
    configuration({ NODE_ENV: 'production', JOTFINCH_SYNC_KEY: key, PUBLIC_ORIGIN: 'http://example.com' }),
  )
  assert.throws(() => configuration({ JOTFINCH_SYNC_KEY: key, S3_BUCKET: 'x' }))
  assert.throws(() =>
    configuration({ NODE_ENV: 'production', JOTFINCH_SYNC_KEY: key, PUBLIC_ORIGIN: 'https://example.com' }),
  )
})

test('authentication, HttpOnly cookie, cross-origin writes, logout, unchecked access', async (t) => {
  const app = await buildApp({ ...cfg, origin: 'https://example.com' })
  t.after(() => app.close())
  assert.deepEqual((await app.inject('/health')).json(), { ok: true })
  assert.equal((await app.inject('/api/changes')).statusCode, 401)
  assert.equal((await app.inject('/api/events')).statusCode, 401)
  const session = { method: 'POST' as const, url: '/api/session', payload: { key } }
  assert.equal((await app.inject({ ...session, payload: { key: 'bad' } })).statusCode, 401)
  const login = await app.inject(session)
  assert.equal(login.statusCode, 200)
  const cookie = login.cookies[0]!
  assert.ok(cookie.httpOnly && cookie.secure)
  assert.notEqual(cookie.value, key)
  const cookies = { [cookie.name]: cookie.value }
  const changes = { url: '/api/changes', cookies }
  assert.equal((await app.inject(changes)).statusCode, 200)
  assert.equal(
    (await app.inject({ ...post(op(create())), headers: { origin: 'https://foreign.invalid' }, cookies }))
      .statusCode,
    403,
  )
  assert.equal((await app.inject({ method: 'DELETE', url: '/api/session', cookies })).cookies[0]?.value, '')
  assert.equal((await app.inject({ url: '/api/attachments/' + randomUUID(), headers })).statusCode, 503)
})

test('reject invalid payloads before other clients can receive them', async (t) => {
  const app = await buildApp(cfg)
  t.after(() => app.close())
  const a = item('a')
  for (const blocks of [[], [a, a], [{ ...a, type: 'image' }], [item('a\nb')], [{ ...a, type: 'new' }]]) {
    const res = await app.inject(post({ opId: randomUUID(), note: { ...create(), blocks } }))
    assert.equal(res.statusCode, 400)
  }
  assert.equal((await app.inject({ url: '/api/changes?since=-1', headers })).statusCode, 400)
  assert.equal((await app.inject({ url: '/api/changes', headers })).json().cursor, 0)
})

test('exact retries survive shutdown and never override a newer edit', async (t) => {
  const path = tmp()
  let app = await buildApp({ ...cfg, sqlite: join(path, 'local.sqlite') })
  t.after(async () => {
    await app.close()
    rmSync(path, { recursive: true })
  })
  const first = op(create())
  const saved = (await app.inject(post(first))).json()
  await app.close()
  app = await buildApp({ ...cfg, sqlite: join(path, 'local.sqlite') })
  const second = op({ ...saved.note, pinned: true })
  assert.equal((await app.inject(post(second))).json().note.rev, 2)
  assert.deepEqual((await app.inject(post(first))).json(), saved)
  assert.equal((await app.inject(post({ ...second, opId: first.opId }))).statusCode, 422)
  const delta = (await app.inject({ url: '/api/changes?since=1', headers })).json()
  assert.equal(delta.cursor, 2)
  assert.equal(delta.notes[0].pinned, true)
})

test('stale simultaneous edits to the same text or deletion preserve server version', async (t) => {
  const app = await buildApp(cfg)
  t.after(() => app.close())
  const base = (await app.inject(post(op(create())))).json().note as Note
  const local = structuredClone(base)
  const remote = structuredClone(base)
  local.blocks[0]!.runs = [run('6')]
  remote.blocks[0]!.runs = [run('12')]
  const latest = (await app.inject(post(op(remote, base)))).json().note
  for (const alternative of [local, { ...base, deleted: true }]) {
    const payload = op(alternative, base)
    const res = await app.inject(post(payload))
    assert.equal(res.statusCode, 409)
    assert.deepEqual(res.json(), { error: 'conflict', note: latest })
    assert.equal((await app.inject(post(payload))).statusCode, 409)
  }
  const removed = (await app.inject(post(op({ ...latest, deleted: true }, latest)))).json()
  assert.ok(removed.note.deleted)
  assert.equal((await app.inject(post(op(local, base)))).statusCode, 409)
  const change = (await app.inject({ url: '/api/changes?since=2', headers })).json()
  assert.equal(change.notes[0].deleted, true)
})

test('paginate changes without skipping the first entry of the next page', async (t) => {
  const app = await buildApp(cfg)
  t.after(() => app.close())
  for (let i = 0; i < 101; i++) await app.inject(post(op(create())))
  const a = (await app.inject({ url: '/api/changes', headers })).json()
  const b = (await app.inject({ url: '/api/changes?since=' + a.cursor, headers })).json()
  assert.deepEqual(
    [a.more, b.more, a.cursor, b.cursor, a.notes.length, b.notes.length],
    [true, false, 100, 101, 100, 1],
  )
})

async function concurrent(store: Store) {
  const start = await store.cursor()
  const payload = op(create())
  const [first, second] = await Promise.all([store.save(payload), store.save(payload)])
  assert.deepEqual(first.outcome, second.outcome)
  assert.equal(await store.cursor(), start + 1)
  const base = first.outcome.note
  const local = structuredClone(base),
    remote = structuredClone(base)
  remote.blocks[0]!.checked = true
  local.blocks[0]!.runs = [run('鸡蛋 × 6')]
  local.pinned = true
  remote.folder = '周末'
  local.blocks.push(item('咖啡'))
  remote.blocks.push(item('吐司'))
  const results = await Promise.all([store.save(op(local, base)), store.save(op(remote, base))])
  assert.ok(results.every((r) => !r.outcome.error))
  const rows = await store.page(start)
  assert.equal(rows.length, 1)
  const merged = rows[0]!.note
  assert.equal(merged.rev, 3)
  assert.deepEqual(
    [merged.pinned, merged.folder, merged.blocks[0]!.checked, merged.blocks[0]!.runs[0]!.text],
    [true, '周末', true, '鸡蛋 × 6'],
  )
  assert.deepEqual(
    merged.blocks.slice(2).map((b) => b.id),
    [local.blocks[2]!.id, remote.blocks[2]!.id].sort(),
  )
  assert.equal(await store.cursor(), start + 3)
}
test('SQLite merges concurrent checklist operations and retries', async (t) => {
  const db = sqlite(':memory:')
  t.after(() => db.close())
  await concurrent(db)
})
const testDb = process.env.JOTFINCH_TEST_DATABASE_URL
test(
  'PostgreSQL runs migrations, preserves writes and serializes racing transactions',
  { skip: !testDb },
  async (t) => {
    const url = new URL(testDb!)
    assert.ok(['localhost', '127.0.0.1'].includes(url.hostname) && url.pathname.endsWith('_test'))
    const db = await postgres(testDb!)
    await concurrent(db)
    assert.ok((await db.volume!()).receipts > 0)
    await budgetAndRestore(db)
    const cursor = await db.cursor()
    await db.close()
    const restarted = await postgres(testDb!)
    t.after(() => restarted.close())
    assert.equal(await restarted.cursor(), cursor)
  },
)

test('serve web index, fallback routes, avoid sending HTML for API paths', async (t) => {
  const dir = tmp()
  writeFileSync(join(dir, 'index.html'), 'home')
  const app = await buildApp({ ...cfg, webRoot: dir })
  t.after(async () => {
    await app.close()
    rmSync(dir, { recursive: true })
  })
  assert.equal((await app.inject('/')).body, 'home')
  assert.equal((await app.inject({ url: '/notes/one', headers: { accept: 'text/html' } })).body, 'home')
  assert.equal((await app.inject({ url: '/api/nope', headers: { accept: 'text/html' } })).statusCode, 404)
})

test('media tickets constrain method and payload, then return original image bytes', async (t) => {
  let file: Buffer = Buffer.alloc(0)
  const storage: Storage = {
    async put(_, bytes) {
      file = bytes
    },
    async get() {
      return { bytes: file, type: 'image/png' }
    },
    close() {},
  }
  const app = await buildApp(cfg, undefined, storage)
  t.after(() => app.close())
  const payload = Buffer.from('89504e470d0a1a0a', 'hex'),
    id = randomUUID()
  const url = '/api/attachments'
  const sign = await app.inject({
    method: 'POST',
    url,
    headers,
    payload: { id, size: payload.length, contentType: 'image/png' },
  })
  const target = new URL(sign.json().url).pathname
  const put = { method: 'PUT' as const, url: target, headers: { 'content-type': 'image/png' }, payload }
  assert.equal((await app.inject(target)).statusCode, 403)
  assert.equal((await app.inject({ ...put, payload: Buffer.from('notapng!') })).statusCode, 400)
  assert.equal((await app.inject({ ...put, payload: Buffer.concat([payload, payload]) })).statusCode, 400)
  assert.equal((await app.inject(put)).statusCode, 200)
  const read = await app.inject({ url: url + '/' + id, headers })
  const result = await app.inject(new URL(read.json().url).pathname)
  assert.equal(result.statusCode, 200)
  assert.deepEqual(result.rawPayload, payload)
})

async function budgetAndRestore(db: Store) {
  const app = await buildApp(cfg, { ...db, close: async () => {} })
  try {
    const start = await db.cursor()
    const a = create()
    a.blocks[0]!.runs = [run('一'.repeat(750000))]
    const base = (await app.inject(post(op(a)))).json().note as Note
    const update = op({ ...base, pinned: true }, base)
    assert.equal((await app.inject(post(update))).statusCode, 200)
    assert.equal((await app.inject(post(update))).statusCode, 200)
    await db.save(op(create()))
    const read = (since: number, mark: string) => app.inject({
      url: '/api/changes?since=' + since,
      headers: { ...headers, 'x-jotfinch-sync': since + ':' + mark },
    })
    const page = (await read(0, '')).json()
    assert.equal(page.reset, false)
    assert.ok(page.checkpoint)
    const data = await db.page(start)
    assert.equal(data.length, 1)
    assert.equal(data[0]!.note.pinned, true)
    assert.equal(data[0]!.more, true)
    const next = (await read(page.cursor, page.checkpoint)).json()
    assert.equal(next.reset, false)
    assert.ok(next.cursor > page.cursor)
    const after = (await read(page.cursor, randomUUID())).json()
    assert.equal(after.reset, true)
    const cursor = await db.cursor()
    const stale = { ...headers, 'x-jotfinch-sync': cursor + ':' + randomUUID() }
    assert.equal((await app.inject({ ...post(op(create())), headers: stale })).statusCode, 412)
    assert.equal(await db.cursor(), cursor)
    const huge = create()
    huge.blocks[0]!.runs = [run('大'.repeat(1400000))]
    assert.equal((await app.inject(post(op(huge)))).statusCode, 413)
    assert.equal(await db.cursor(), cursor)
    assert.equal((await app.inject('/ready')).statusCode, 200)
  } finally {
    await app.close()
  }
}

test('SQLite pages by size and rejects writes on missing checkpoints without affecting old clients', async t => {
  const db = sqlite(':memory:')
  t.after(() => db.close())
  await budgetAndRestore(db)
})

test('readiness reflects a database outage without taking down liveness', async t => {
  const db = sqlite(':memory:')
  db.cursor = async () => { throw Error('offline') }
  const app = await buildApp(cfg, db)
  t.after(() => app.close())
  assert.equal((await app.inject('/ready')).statusCode, 503)
  assert.equal((await app.inject('/health')).statusCode, 200)
})
