import test from 'node:test'
import assert from 'node:assert/strict'
import * as nodeFs from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { storageRuntime, openDb } from './storage-runtime.mjs'

const { EditBurst, SyncWork, Journal, Network, Store, DB_CHANGED_EVENT, accountSpace, storeFor,
  backgroundSync, installNativeAdapters, makeNote, makeBlock, uuid, finishWork, retryWork,
  resolveSyncWork } = storageRuntime()

test('typing is debounced for 400 ms with a 2 s ceiling, including after a clock change', () => {
  const burst = new EditBurst()
  for (let t = 0; t <= 2200; t += 100) {
    assert.equal(burst.delay(t), Math.min(400, Math.max(0, 2000 - t)))
  }
  burst.reset()
  assert.equal(burst.delay(2300), 400)
  assert.equal(burst.delay(1800), 400)
})

function scheduler() {
  const jobs = new Map()
  return {
    jobs,
    NetworkType: { NETWORK_TYPE_ANY: 0 },
    obtainAllWorks: async () => [...jobs.values()],
    startWork: work => jobs.set(work.workId, work),
    stopWork: (work, remove) => { if (remove) jobs.delete(work.workId) }
  }
}

test('one network-constrained retry survives more edits and is cleared by pause or a switch during registration', async () => {
  const os = scheduler()
  installNativeAdapters({ workScheduler: os })
  const work = new SyncWork()
  await work.update('alice', true)
  const first = os.jobs.get(2)
  assert.equal(first.earliestStartTime, 15000)
  assert.ok(first.isPersisted)
  assert.equal(first.networkType, os.NetworkType.NETWORK_TYPE_ANY)
  assert.equal(os.jobs.get(1).repeatCycleTime, 30 * 60 * 1000)
  await work.update('alice', true, true)
  assert.equal(os.jobs.get(2), first)
  await work.update('alice', false)
  assert.equal(os.jobs.size, 1)
  const pending = work.update('alice', true)
  await work.update('bob', true)
  await pending
  for (const job of os.jobs.values()) assert.equal(job.parameters.space, 'bob')
  const reschedule = work.update('bob', true, true)
  await work.update('', false)
  await reschedule
  assert.equal(os.jobs.size, 0)
})

test('a callback without parameters recovers only its own registered job and retains the original account', async () => {
  const os = scheduler()
  installNativeAdapters({ workScheduler: os })
  const work = new SyncWork()
  await work.update('alice', true)
  const first = os.jobs.get(2)
  const signal = { workId: 2 }
  assert.equal(await resolveSyncWork(signal), first)
  await work.update('bob', true)
  assert.equal((await resolveSyncWork(signal)).parameters.space, 'bob')
  assert.equal((await resolveSyncWork(first)).parameters.space, 'alice')
  assert.equal(await resolveSyncWork({ ...signal, parameters: { space: '' } }), undefined)
  assert.equal(await resolveSyncWork({ ...signal, parameters: {} }), os.jobs.get(2))
  assert.equal(await resolveSyncWork({ ...signal, parameters: { space: 0 } }), undefined)
  assert.equal(await resolveSyncWork({ workId: 99, parameters: { space: 'bob' } }), undefined)
  for (const changed of [{ bundleName: 'other' }, { abilityName: 'NotSync' }, { parameters: {} }]) {
    os.jobs.set(2, { ...first, ...changed })
    assert.equal(await resolveSyncWork(signal), undefined)
  }
  await work.update('', false)
  assert.equal(await resolveSyncWork(signal), undefined)
  os.obtainAllWorks = async () => { throw new Error('OS policy') }
  assert.equal(await resolveSyncWork(signal), undefined)
  assert.equal(await resolveSyncWork(first), first)
})

let currentDb
const dbProxy = {
  executeSync: (...args) => currentDb.executeSync(...args),
  querySqlSync: (...args) => currentDb.querySqlSync(...args),
  beginTransaction: () => currentDb.beginTransaction(),
  commit: () => currentDb.commit(),
  rollBack: () => currentDb.rollBack(),
  close: () => currentDb.close(),
  on: (...args) => currentDb.on(...args),
  off: (...args) => currentDb.off(...args),
  emit: (...args) => currentDb.emit(...args)
}
function useDb(t) {
  const db = openDb()
  currentDb = db
  t.after(() => db.close())
  return db
}

test('reconnect, blocked image download, signed ticket expiry, background flush and cancellation', async t => {
  const db = useDb(t)
  const os = scheduler()
  const profile = { id: uuid(), server: 'https://notes.test', user: '小鸟', key: uuid() }
  const space = accountSpace(profile)
  new Journal(db, 'device').selectSession(JSON.stringify(profile), profile.server, space)
  const journal = new Journal(db, space)
  const context = { filesDir: '/test' }
  const app = storeFor(context)
  t.after(() => { app.stop() })
  let online = false
  const watchers = []
  const posts = []
  let cancelled = 0, requested = 0, saved = 0, streams = 0, notices = 0
  let delayed
  let waitForMedia
  const mediaStarted = new Promise(resolve => { waitForMedia = resolve })
  let failTicket
  const ticket = new Promise(resolve => { failTicket = resolve })
  const reply = data => ({ responseCode: 200, result: JSON.stringify(data) })
  const request = async (url, opts) => {
    if (!online) throw Error('offline')
    const path = new URL(url).pathname
    if (path === '/api/auth/me') return reply({ user: { id: profile.id } })
    if (path === '/api/changes') return reply({ notes: [], more: false, cursor: 0 })
    if (path === '/api/notes') {
      const { note } = JSON.parse(opts.extraData)
      posts.push(note.id)
      if (delayed) await delayed
      return reply({ note: { ...note, rev: note.rev + 1 } })
    }
    if (path.startsWith('/api/attachments/')) return reply({ url: profile.server + '/api/media/ticket' })
    assert.equal(opts.header.Authorization, undefined)
    assert.equal(path, '/api/media/ticket')
    waitForMedia()
    return ticket
  }
  installNativeAdapters({
    workScheduler: os,
    networks: {
      createNetConnection: () => ({
        on(type, cb) { assert.equal(type, 'netAvailable'); watchers.push(cb) },
        register(cb) { cb() }, unregister(cb) { cb() }
      })
    },
    backgroundTaskManager: {
      requestSuspendDelay: () => ({ requestId: ++requested }),
      cancelSuspendDelay: () => { cancelled++ }
    },
    asset: { Tag: {}, ReturnType: {}, querySync: () => [new Map([[undefined, Buffer.from('token')]])] },
    fs: {
      accessSync: path => !path.endsWith(imageId),
      access: async path => !path.endsWith(imageId)
    },
    relationalStore: { getRdbStore: async () => dbProxy, SecurityLevel: {} },
    http: {
      createHttp: () => ({ request, destroy() {}, on() {},
        requestInStream() { streams++; return new Promise(() => {}) } }),
      InterceptorType: {}, RequestMethod: { POST: 'POST', GET: 'GET' }, HttpDataType: {},
      HttpInterceptorChain: class { addChain() { return true } apply() { return true } }
    }
  })
  const imageId = uuid()
  await app.ready()
  app.checkpoint = () => { saved++ }
  app.changed = () => { notices++ }
  app.start()
  const image = { ...makeBlock('image'), attachmentId: imageId }
  const first = app.save({ ...makeNote(), blocks: [makeBlock('title', '未上传'), image] })
  await app.sync()
  assert.match(app.status, /重试/)
  assert.equal(app.pending, 2)
  online = true
  watchers[0]()
  await mediaStarted
  assert.deepEqual(posts, [first.id])
  assert.equal(streams, 1)
  const other = app.save({ ...makeNote(), blocks: [makeBlock('title', '不被大图阻塞')] })
  await app.sync()
  assert.deepEqual(posts, [first.id, other.id])
  assert.equal(app.pending, 1)
  failTicket({ responseCode: 403 })
  await new Promise(resolve => setImmediate(resolve))
  assert.match(app.status, /图片/)
  assert.equal(app.space, space)
  // A work request for the previous account has no authority to sync this one.
  const last = app.save({ ...makeNote(), blocks: [makeBlock('title', '进入后台')] })
  app.stop()
  watchers[0]()
  await backgroundSync(context, () => false, 'other')
  assert.equal(posts.length, 2)
  await app.background()
  assert.equal(posts.at(-1), last.id)
  assert.equal(saved, 1)
  assert.equal(cancelled, requested)
  assert.equal(cancelled, 1)
  let resume
  delayed = new Promise(resolve => { resume = resolve })
  const paused = app.save({ ...makeNote(), blocks: [makeBlock('title', '停止时不应用晚到的回执')] })
  const flush = app.background()
  await new Promise(resolve => setImmediate(resolve))
  assert.equal(posts.at(-1), paused.id)
  app.setPaused(true)
  resume()
  await flush
  assert.equal(journal.note(paused.id).rev, 0)
  assert.equal(cancelled, 2)
  assert.ok(notices > 0)
  assert.equal(os.jobs.size, 0)
})

test('incomplete background work retries with bounded backoff and releases the finished request', async () => {
  const os = scheduler()
  installNativeAdapters({ workScheduler: os })
  const service = new SyncWork()
  await service.update('alice', true)
  let current = os.jobs.get(2)
  for (let attempt = 1; attempt <= 8; attempt++) {
    await retryWork(current, () => true)
    const next = os.jobs.get(current.workId === 2 ? 3 : 2)
    assert.equal(next.parameters.space, 'alice')
    assert.equal(next.earliestStartTime, Math.min(900000, 15000 * 2 ** attempt))
    finishWork(current)
    finishWork(os.jobs.get(1))
    assert.equal(os.jobs.size, 2)
    await service.update('alice', true, true)
    assert.equal(os.jobs.get(next.workId), next)
    current = next
  }
  let active = true
  const stale = retryWork(current, () => active)
  active = false
  await stale
  assert.equal(os.jobs.size, 2)
  await service.update('', false)
  assert.equal(os.jobs.size, 0)
})

test('SyncWork, resolveSyncWork, and retryWork propagate runtime bundleName for .test builds', async () => {
  const os = scheduler()
  installNativeAdapters({ workScheduler: os })
  const testBundle = 'plus.aimo.jotfinchos.test'
  const work = new SyncWork(testBundle)
  await work.update('alice', true)
  assert.equal(os.jobs.get(1).bundleName, testBundle)
  assert.equal(os.jobs.get(2).bundleName, testBundle)
  // Default bundleName does not match a .test registration; runtime bundleName does.
  assert.equal(await resolveSyncWork({ workId: 2 }), undefined)
  assert.equal(await resolveSyncWork({ workId: 2 }, testBundle), os.jobs.get(2))
  await retryWork(os.jobs.get(2), () => true, testBundle)
  assert.equal(os.jobs.get(3).bundleName, testBundle)
  // Without explicit 3rd arg, retryWork preserves previous.bundleName.
  await retryWork(os.jobs.get(3), () => true)
  assert.equal(os.jobs.get(2).bundleName, testBundle)
  await work.update('', false)
  assert.equal(os.jobs.size, 0)
})

test('Store caches owner verification per session, resets on token/account change, and backgroundSync always verifies', async t => {
  const db = useDb(t)
  const os = scheduler()
  const profile = { id: uuid(), server: 'https://notes.test', user: '小鸟', key: uuid() }
  const space = accountSpace(profile)
  new Journal(db, 'device').selectSession(JSON.stringify(profile), profile.server, space)
  let token = 'token-1'
  let meCalls = 0
  const context = { filesDir: '/test', applicationInfo: { name: 'plus.aimo.jotfinchos.test' } }
  const reply = data => ({ responseCode: 200, result: JSON.stringify(data) })
  installNativeAdapters({
    workScheduler: os,
    networks: { createNetConnection: () => ({ on() {}, register(cb) { cb() }, unregister(cb) { cb() } }) },
    backgroundTaskManager: { requestSuspendDelay: () => ({ requestId: 1 }), cancelSuspendDelay() {} },
    asset: { Tag: {}, ReturnType: {}, querySync: () => [new Map([[undefined, Buffer.from(token)]])] },
    fs: { accessSync: () => true, access: async () => true },
    relationalStore: { getRdbStore: async () => dbProxy, SecurityLevel: {} },
    http: {
      createHttp: () => ({
        async request(url, opts) {
          const path = new URL(url).pathname
          if (path === '/api/auth/me') {
            meCalls++
            return reply({ user: { id: profile.id } })
          }
          if (path === '/api/notes') {
            const { note } = JSON.parse(opts.extraData)
            return reply({ note: { ...note, rev: note.rev + 1 } })
          }
          return reply({ notes: [], more: false, cursor: 0 })
        },
        destroy() {},
        on() {},
        requestInStream: () => new Promise(() => {})
      }),
      InterceptorType: {}, RequestMethod: { POST: 'POST', GET: 'GET' }, HttpDataType: {},
      HttpInterceptorChain: class { addChain() { return true } apply() { return true } }
    }
  })
  const app = new Store(context)
  t.after(() => { app.stop() })
  await app.ready()
  app.start()
  await app.sync()
  assert.equal(meCalls, 1)
  // Subsequent syncs in the same active session do not repeat /api/auth/me.
  app.save({ ...makeNote(), blocks: [makeBlock('title', '二次同步')] })
  await app.sync()
  await app.sync()
  assert.equal(meCalls, 1)
  // Re-entering foreground with the same token keeps owner verified.
  app.stop()
  app.start()
  await app.sync()
  assert.equal(meCalls, 1)
  // A rotated token forces re-verification.
  app.stop()
  token = 'token-2'
  app.start()
  await app.sync()
  assert.equal(meCalls, 2)
  // WorkScheduler backgroundSync always verifies owner.
  app.stop()
  await backgroundSync(context)
  assert.equal(meCalls, 3)
  // Runtime bundleName was also applied by Store's SyncWork.
  assert.equal(os.jobs.get(1).bundleName, 'plus.aimo.jotfinchos.test')
})

test('Network.abort and Store.cancel actively destroy in-flight HTTP requests once without double-destroy', async t => {
  const db = useDb(t)
  const os = scheduler()
  const profile = { id: uuid(), server: 'https://notes.test', user: '小鸟', key: uuid() }
  const space = accountSpace(profile)
  new Journal(db, 'device').selectSession(JSON.stringify(profile), profile.server, space)
  const imageId = uuid()
  const destroyCounts = new Map()
  let mediaInflight
  const mediaStarted = new Promise(resolve => { mediaInflight = resolve })
  const reply = data => ({ responseCode: 200, result: JSON.stringify(data) })
  let reqSeq = 0
  installNativeAdapters({
    workScheduler: os,
    networks: { createNetConnection: () => ({ on() {}, register(cb) { cb() }, unregister(cb) { cb() } }) },
    backgroundTaskManager: { requestSuspendDelay: () => ({ requestId: 1 }), cancelSuspendDelay() {} },
    asset: { Tag: {}, ReturnType: {}, querySync: () => [new Map([[undefined, Buffer.from('token')]])] },
    fs: { accessSync: path => !path.endsWith(imageId), access: async path => !path.endsWith(imageId) },
    relationalStore: { getRdbStore: async () => dbProxy, SecurityLevel: {} },
    http: {
      createHttp() {
        const id = ++reqSeq
        destroyCounts.set(id, 0)
        let rejectPending
        return {
          async request(url, opts) {
            const path = new URL(url).pathname
            if (path === '/api/auth/me') return reply({ user: { id: profile.id } })
            if (path === '/api/changes') return reply({ notes: [], more: false, cursor: 0 })
            if (path === '/api/notes') {
              const { note } = JSON.parse(opts.extraData)
              return reply({ note: { ...note, rev: note.rev + 1 } })
            }
            if (path.startsWith('/api/attachments/')) return reply({ url: profile.server + '/api/media/largeimg' })
            assert.equal(path, '/api/media/largeimg')
            mediaInflight(id)
            return new Promise((_, reject) => { rejectPending = reject })
          },
          destroy() {
            destroyCounts.set(id, destroyCounts.get(id) + 1)
            rejectPending?.(new Error('The request has been canceled'))
          },
          on() {},
          requestInStream: () => new Promise(() => {})
        }
      },
      InterceptorType: {}, RequestMethod: { POST: 'POST', GET: 'GET' }, HttpDataType: {},
      HttpInterceptorChain: class { addChain() { return true } apply() { return true } }
    }
  })
  const app = new Store({ filesDir: '/test' })
  t.after(() => { app.stop() })
  await app.ready()
  app.start()
  app.save({ ...makeNote(), blocks: [makeBlock('title', '含大图'), { ...makeBlock('image'), attachmentId: imageId }] })
  await app.sync()
  const mediaReqId = await mediaStarted
  assert.equal(destroyCounts.get(mediaReqId), 0)
  // Pausing calls Store.cancel() -> Network.abort(), immediately destroying the in-flight image request.
  app.setPaused(true)
  await new Promise(resolve => setImmediate(resolve))
  assert.equal(destroyCounts.get(mediaReqId), 1)
  for (const [id, count] of destroyCounts) {
    assert.equal(count, 1, `HttpRequest #${id} should be destroyed exactly once`)
  }
})

test('Network.transfer uses async fs APIs for image upload and download', async t => {
  const dir = nodeFs.mkdtempSync(join(tmpdir(), 'finch-async-fs-'))
  const db = openDb()
  t.after(() => { db.close(); nodeFs.rmSync(dir, { recursive: true, force: true }) })
  const profile = { id: uuid(), server: 'https://notes.test', user: '小鸟', key: uuid() }
  const space = accountSpace(profile)
  const journal = new Journal(db, space)
  const png = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/a2kAAAAASUVORK5CYII=', 'base64')
  const uploadId = uuid()
  const downloadId = uuid()
  nodeFs.writeFileSync(join(dir, uploadId), png)
  journal.stageImage(uploadId, 'image/png')
  journal.save({ ...makeNote(), blocks: [{ ...makeBlock('image'), attachmentId: uploadId }] }, false)
  const asyncOps = []
  const stored = new Map()
  installNativeAdapters({
    fs: {
      OpenMode: { READ_ONLY: nodeFs.constants.O_RDONLY, WRITE_ONLY: nodeFs.constants.O_WRONLY, CREATE: nodeFs.constants.O_CREAT },
      openSync() { throw new Error('sync openSync must not be called by Network.transfer') },
      readSync() { throw new Error('sync readSync must not be called by Network.transfer') },
      writeSync() { throw new Error('sync writeSync must not be called by Network.transfer') },
      accessSync() { throw new Error('sync accessSync must not be called by Network.transfer') },
      open: async (p, flags) => { asyncOps.push('open'); return { fd: nodeFs.openSync(p, flags) } },
      close: async f => { asyncOps.push('close'); nodeFs.closeSync(f.fd ?? f) },
      stat: async fd => { asyncOps.push('stat'); return nodeFs.fstatSync(fd) },
      read: async (fd, buf) => { asyncOps.push('read'); return nodeFs.readSync(fd, new Uint8Array(buf)) },
      write: async (fd, buf) => { asyncOps.push('write'); return nodeFs.writeSync(fd, new Uint8Array(buf)) },
      fsync: async fd => { asyncOps.push('fsync'); nodeFs.fsyncSync(fd) },
      rename: async (a, b) => { asyncOps.push('rename'); nodeFs.renameSync(a, b) },
      access: async p => { asyncOps.push('access'); return nodeFs.existsSync(p) },
      unlink: async p => { asyncOps.push('unlink'); nodeFs.unlinkSync(p) }
    },
    http: {
      createHttp: () => ({
        async request(url, opts) {
          const path = new URL(url).pathname
          if (path === '/api/attachments') return { responseCode: 200, result: JSON.stringify({ url: profile.server + '/api/media/up1' }) }
          if (path === '/api/media/up1') {
            stored.set(uploadId, Buffer.from(opts.extraData))
            return { responseCode: 200, result: '' }
          }
          if (path === '/api/attachments/' + downloadId) return { responseCode: 200, result: JSON.stringify({ url: profile.server + '/api/media/down1' }) }
          if (path === '/api/media/down1') {
            return { responseCode: 200, result: Uint8Array.from(png).buffer }
          }
          throw new Error('unexpected ' + path)
        },
        destroy() {}
      }),
      InterceptorType: {}, RequestMethod: { PUT: 'PUT', POST: 'POST', GET: 'GET' }, HttpDataType: { STRING: 1, ARRAY_BUFFER: 2 },
      HttpInterceptorChain: class { addChain() { return true } apply() { return true } }
    }
  })
  const net = new Network(profile, 'token')
  assert.equal(await net.syncMedia(journal, dir, () => {}), true)
  assert.deepEqual(stored.get(uploadId), png)
  journal.pull({
    cursor: 1, more: false,
    notes: [{ ...makeNote(), rev: 1, blocks: [{ ...makeBlock('image'), attachmentId: downloadId }] }]
  })
  assert.equal(await net.syncMedia(journal, dir, () => {}), true)
  assert.deepEqual(nodeFs.readFileSync(join(dir, downloadId)), png)
  for (const op of ['open', 'stat', 'read', 'write', 'fsync', 'rename', 'access', 'close']) {
    assert.ok(asyncOps.includes(op), `expected async fs.${op} to be called`)
  }
})

test('SSE reconnect uses jittered exponential backoff up to 60s and resets on SSE event', async t => {
  const db = useDb(t)
  const os = scheduler()
  const profile = { id: uuid(), server: 'https://notes.test', user: '小鸟', key: uuid() }
  const space = accountSpace(profile)
  new Journal(db, 'device').selectSession(JSON.stringify(profile), profile.server, space)
  const origRandom = Math.random
  const origNow = Date.now
  const origSetTimeout = globalThis.setTimeout
  const origClearTimeout = globalThis.clearTimeout
  let now = 100000
  const scheduled = []
  let streamHandlers = []
  const reply = data => ({ responseCode: 200, result: JSON.stringify(data) })
  Math.random = () => 0.5 // deterministic jitter = 250ms
  Date.now = () => now
  globalThis.setTimeout = (fn, delay) => {
    const entry = { fn, delay, cleared: false }
    scheduled.push(entry)
    return entry
  }
  globalThis.clearTimeout = entry => { if (entry && typeof entry === 'object') entry.cleared = true }
  t.after(() => {
    Math.random = origRandom
    Date.now = origNow
    globalThis.setTimeout = origSetTimeout
    globalThis.clearTimeout = origClearTimeout
    app.stop()
  })
  installNativeAdapters({
    workScheduler: os,
    networks: { createNetConnection: () => ({ on() {}, register(cb) { cb() }, unregister(cb) { cb() } }) },
    backgroundTaskManager: { requestSuspendDelay: () => ({ requestId: 1 }), cancelSuspendDelay() {} },
    asset: { Tag: {}, ReturnType: {}, querySync: () => [new Map([[undefined, Buffer.from('token')]])] },
    fs: { accessSync: () => true, access: async () => true },
    relationalStore: { getRdbStore: async () => dbProxy, SecurityLevel: {} },
    http: {
      createHttp: () => ({
        async request(url) {
          const path = new URL(url).pathname
          if (path === '/api/auth/me') return reply({ user: { id: profile.id } })
          return reply({ notes: [], more: false, cursor: 0 })
        },
        destroy() {},
        on(type, cb) {
          if (type === 'dataReceive') streamHandlers.at(-1).onData = cb
        },
        requestInStream() {
          return new Promise(resolve => { streamHandlers.at(-1).end = resolve })
        }
      }),
      InterceptorType: {}, RequestMethod: { POST: 'POST', GET: 'GET' }, HttpDataType: {},
      HttpInterceptorChain: class { addChain() { return true } apply() { return true } }
    }
  })
  const app = new Store({ filesDir: '/test' })
  await app.ready()
  app.start()
  const openStream = async () => {
    streamHandlers.push({})
    await app.sync()
    return streamHandlers.at(-1)
  }
  // 1st drop: 1500 + 250 = 1750ms
  const s1 = await openStream()
  s1.end()
  await Promise.resolve()
  assert.equal(scheduled.at(-1).delay, 1750)
  // Before retryAt, sync does not open a new stream.
  now += 1000
  await app.sync()
  assert.equal(streamHandlers.length, 1)
  // After retryAt, 2nd stream opens; dropping it backs off to 3000 + 250 = 3250ms.
  now += 800
  const s2 = await openStream()
  s2.end()
  await Promise.resolve()
  assert.equal(scheduled.at(-1).delay, 3250)
  // 3rd drop: 6000 + 250 = 6250ms (capped schedule poll at 4000ms, retryAt at +6250ms).
  now += 3300
  const s3 = await openStream()
  s3.end()
  await Promise.resolve()
  assert.equal(scheduled.at(-1).delay, 4000)
  // Receiving an SSE event on the next stream resets backoff back to 1500 + 250 = 1750ms.
  now += 6300
  const s4 = await openStream()
  s4.onData(Uint8Array.from(Buffer.from('data:{"cursor":0}\n')).buffer)
  s4.end()
  await Promise.resolve()
  assert.equal(scheduled.at(-1).delay, 1750)
})

test('cross-process RDB emit notifies foreground Store and triggers refresh/sync', async t => {
  const db = useDb(t)
  const listeners = new Map()
  db.on = (event, interProcess, cb) => {
    assert.equal(interProcess, true)
    if (!listeners.has(event)) listeners.set(event, new Set())
    listeners.get(event).add(cb)
  }
  db.off = (event, interProcess, cb) => {
    assert.equal(interProcess, true)
    listeners.get(event)?.delete(cb)
  }
  db.emit = event => {
    for (const cb of listeners.get(event) ?? []) cb()
  }
  const os = scheduler()
  const profile = { id: uuid(), server: 'https://notes.test', user: '小鸟', key: uuid() }
  const space = accountSpace(profile)
  new Journal(db, 'device').selectSession(JSON.stringify(profile), profile.server, space)
  let remotePulled = false
  const reply = data => ({ responseCode: 200, result: JSON.stringify(data) })
  installNativeAdapters({
    workScheduler: os,
    networks: { createNetConnection: () => ({ on() {}, register(cb) { cb() }, unregister(cb) { cb() } }) },
    backgroundTaskManager: { requestSuspendDelay: () => ({ requestId: 1 }), cancelSuspendDelay() {} },
    asset: { Tag: {}, ReturnType: {}, querySync: () => [new Map([[undefined, Buffer.from('token')]])] },
    fs: { accessSync: () => true, access: async () => true },
    relationalStore: { getRdbStore: async () => dbProxy, SecurityLevel: {} },
    http: {
      createHttp: () => ({
        async request(url) {
          const path = new URL(url).pathname
          if (path === '/api/auth/me') return reply({ user: { id: profile.id } })
          if (!remotePulled) {
            remotePulled = true
            return reply({
              cursor: 1, more: false,
              notes: [{ ...makeNote(), rev: 1, blocks: [makeBlock('title', '后台拉取')] }]
            })
          }
          return reply({ notes: [], more: false, cursor: 1 })
        },
        destroy() {},
        on() {},
        requestInStream: () => new Promise(() => {})
      }),
      InterceptorType: {}, RequestMethod: { POST: 'POST', GET: 'GET' }, HttpDataType: {},
      HttpInterceptorChain: class { addChain() { return true } apply() { return true } }
    }
  })
  const app = new Store({ filesDir: '/test' })
  t.after(() => { app.stop() })
  await app.ready()
  let changeEvents = 0
  app.changed = () => { changeEvents++ }
  app.start()
  assert.equal(listeners.get(DB_CHANGED_EVENT)?.size, 1)
  // Simulate FormAbility toggling a task in another process and emitting DB_CHANGED_EVENT.
  const before = changeEvents
  db.emit(DB_CHANGED_EVENT)
  assert.equal(changeEvents, before + 1)
  // Stop foreground, run backgroundSync, and verify it emits DB_CHANGED_EVENT when updated.
  app.stop()
  assert.equal(listeners.get(DB_CHANGED_EVENT)?.size, 0)
  let emitted = 0
  db.on(DB_CHANGED_EVENT, true, () => { emitted++ })
  await backgroundSync({ filesDir: '/test' })
  assert.equal(emitted, 1)
})

test('extension edits schedule once without a foreground UI and respect pause and account changes', async t => {
  const db = openDb()
  t.after(() => db.close())
  const os = scheduler()
  installNativeAdapters({ workScheduler: os })
  const account = { id: uuid(), server: 'https://notes.test' }
  const space = accountSpace(account)
  const journal = new Journal(db, space)
  new Journal(db, 'device').selectSession(JSON.stringify(account), account.server, space)
  journal.save(makeNote(), false)
  const { externalWrite, enqueueExternalSync } = storageRuntime()
  const context = { applicationInfo: { name: 'plus.aimo.jotfinchos.test' } }
  journal.set('paused', '1')
  await externalWrite(context, db)
  assert.equal(os.jobs.size, 0)
  journal.set('paused', '0')
  await externalWrite(context, db)
  const first = os.jobs.get(2)
  assert.equal(first.parameters.space, space)
  assert.equal(first.bundleName, context.applicationInfo.name)
  await externalWrite(context, db)
  assert.equal(os.jobs.get(2), first)
  os.jobs.clear()
  let active = true
  os.obtainAllWorks = async () => { active = false; return [] }
  await enqueueExternalSync(space, context.applicationInfo.name, () => active)
  assert.equal(os.jobs.size, 0)
})
