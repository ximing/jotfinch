import test from 'node:test'
import assert from 'node:assert/strict'
import { storageRuntime, openDb } from './storage-runtime.mjs'

const { installNativeAdapters, storeFor, accountSpace, Journal, makeBlock, makeNote, uuid } = storageRuntime()

test('cold launch can retry a failed database or locked vault without losing local work or expiring the account', async t => {
  const db = openDb()
  const account = { id: uuid(), server: 'https://notes.test', user: '小鸟', key: uuid() }
  const scope = accountSpace(account)
  new Journal(db, 'device').selectSession(JSON.stringify(account), account.server, scope)
  const note = new Journal(db, scope).save({ ...makeNote(), blocks: [makeBlock('title', '离线备忘')] })
  const store = storeFor({ filesDir: '/private' })
  t.after(() => { store.stop(); db.close() })
  let attempts = 0
  let locked = true
  const requests = []
  installNativeAdapters({
    fs: { accessSync: () => true },
    relationalStore: {
      SecurityLevel: {},
      async getRdbStore() {
        if (++attempts === 1) throw Error('temporarily unavailable')
        return db
      }
    },
    asset: {
      Tag: { SECRET: 'secret' }, ErrorCode: { NOT_FOUND: 1 }, ReturnType: {},
      querySync() {
        if (locked) throw Object.assign(Error('locked'), { code: 2 })
        return [new Map([['secret', Buffer.from('session')]])]
      }
    },
    http: {
      createHttp: () => ({
        async request(url, opts) {
          const path = new URL(url).pathname
          requests.push(path)
          assert.equal(opts.header.Authorization, 'Bearer session')
          const response = path.endsWith('/me') ? { user: account } :
            path.endsWith('/notes') ? { note: { ...JSON.parse(opts.extraData).note, rev: 1 } } :
              { notes: [], more: false, cursor: 0 }
          return { responseCode: 200, result: JSON.stringify(response) }
        },
        on() {}, destroy() {}, requestInStream: () => new Promise(() => {})
      }),
      RequestMethod: { GET: 'GET', POST: 'POST' }, InterceptorType: {}, HttpDataType: {},
      HttpInterceptorChain: class { addChain() { return true } apply() { return true } }
    }
  })
  store.start()
  await Promise.all([assert.rejects(store.ready(), /数据库/), assert.rejects(store.ready(), /数据库/)])
  assert.equal(attempts, 1)
  assert.equal(store.initialized, false)
  await assert.rejects(store.ready(), /解锁/)
  assert.equal(store.initialized, false)
  locked = false
  await store.ready()
  assert.equal(attempts, 2)
  assert.equal(store.space, scope)
  assert.deepEqual(store.note(note.id), note)
  store.stop()
  locked = true
  store.start()
  assert.match(store.status, /解锁/)
  assert.equal(store.expired, false)
  await store.sync()
  assert.deepEqual(requests, [])
  assert.equal(store.pending, 1)
  locked = false
  await store.sync()
  assert.deepEqual(requests, ['/api/auth/me', '/api/notes', '/api/changes'])
  assert.equal(store.pending, 0)
  assert.equal(store.space, scope)
})
