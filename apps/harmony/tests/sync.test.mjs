import test from 'node:test'
import assert from 'node:assert/strict'
import { storageRuntime, openDb } from './storage-runtime.mjs'

const { EditBurst, SyncWork, Journal, accountSpace, storeFor, backgroundSync,
  installNativeAdapters, makeNote, makeBlock, uuid, finishWork, retryWork, resolveSyncWork } = storageRuntime()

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

test('reconnect, blocked image download, signed ticket expiry, background flush and cancellation', async t => {
  const db = openDb()
  const os = scheduler()
  const profile = { id: uuid(), server: 'https://notes.test', user: '小鸟', key: uuid() }
  const space = accountSpace(profile)
  new Journal(db, 'device').selectSession(JSON.stringify(profile), profile.server, space)
  const journal = new Journal(db, space)
  const context = { filesDir: '/test' }
  const app = storeFor(context)
  t.after(() => { app.stop(); db.close() })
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
    fs: { accessSync: path => !path.endsWith(imageId) },
    relationalStore: { getRdbStore: async () => db, SecurityLevel: {} },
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
