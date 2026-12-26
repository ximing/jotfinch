import { test } from 'node:test'
import assert from 'node:assert/strict'
import { storageRuntime, openDb, keychain } from './storage-runtime.mjs'

const { installNativeAdapters, storeFor, backgroundSync, makeNote, makeBlock, uuid } = storageRuntime()

test('switching accounts and pausing never upload another space, expired sessions preserve offline work', async t => {
  const db = openDb()
  t.after(() => db.close())
  const vault = new Map()
  const alice = uuid(), bob = uuid()
  const pushes = []
  const revoked = []
  let expired = 0
  let revokeFails = false
  let browser
  let beforeAck
  const context = { filesDir: '/private', openLink: async link => { browser = new URL(link) } }
  async function request(url, opts) {
    const endpoint = new URL(url).pathname
    const reply = data => ({ responseCode: 200, result: JSON.stringify(data) })
    const id = opts.header['X-Jotfinch-User']
    if (endpoint === '/api/auth/native-exchange') {
      const { client, code, verifier } = JSON.parse(opts.extraData)
      assert.equal(client, 'android')
      assert.equal(browser.searchParams.get('challenge'), storageRuntime().digest(verifier))
      assert.equal(id, undefined)
      return reply({ user: { id: code, name: '测试用户', email: 'finch@example.test' }, token: 'test-' + code })
    }
    assert.equal(opts.header.Authorization, 'Bearer test-' + id)
    if (endpoint === '/api/auth/me') return expired ? { responseCode: expired } : reply({ user: { id } })
    if (endpoint === '/api/auth/logout') {
      revoked.push(id)
      if (revokeFails) throw Error('offline')
      return reply({ ok: true })
    }
    if (endpoint === '/api/notes') {
      const { note, opId } = JSON.parse(opts.extraData)
      pushes.push({ id, note: note.id, opId })
      beforeAck?.()
      return reply({ note: { ...note, rev: note.rev + 1 } })
    }
    assert.equal(endpoint, '/api/changes')
    return reply({ cursor: 0, notes: [], more: false })
  }
  installNativeAdapters({
    asset: keychain(vault),
    fs: { accessSync: () => true },
    relationalStore: { getRdbStore: async () => db, SecurityLevel: {} },
    http: {
      createHttp: () => ({ request, destroy() {} }),
      InterceptorType: { REDIRECTION: 1 }, RequestMethod: { POST: 'POST', GET: 'GET' }, HttpDataType: {},
      HttpInterceptorChain: class { addChain() { return true } apply() { return true } }
    }
  })
  const store = storeFor(context)
  await store.ready()
  const save = label => store.save({ ...makeNote(), blocks: [makeBlock('title', label)] })
  const login = async (id, switching = false) => {
    await store.login(switching)
    assert.equal(browser.searchParams.has('switch'), switching)
    if (switching) assert.equal(store.space, 'local')
    const uri = 'jotfinch://auth/callback?state=' + browser.searchParams.get('state') + '&code=' + id
    await assert.rejects(store.callback(uri + '&code=wrong'))
    await store.callback(uri)
    await assert.rejects(store.callback(uri))
  }
  const local = save('本机')
  await login(alice)
  assert.equal(store.user, '测试用户 · finch@example.test')
  const first = save('甲')
  const position = { section: 'folder', folder: '收集箱', tasks: false, query: '甲', drawer: false,
    selecting: true, selected: [first.id], first: 4, top: -20, editor: { id: first.id, start: 1, end: 1, scroll: 12 } }
  const originalSpace = store.space
  const originalSession = store.sessionValid()
  assert.ok(originalSession())
  store.saveWorkspace(originalSpace, position)
  assert.deepEqual(store.workspace(), position)
  store.setPaused(true)
  await backgroundSync(context)
  await store.sync()
  assert.deepEqual(pushes, [])
  await login(bob, true)
  store.saveWorkspace(originalSpace, position)
  assert.equal(store.workspace(), undefined)
  assert.deepEqual(store.notes(), [])
  assert.equal(store.paused, false)
  assert.deepEqual(store.local().notes(), [local])
  const second = save('乙')
  await backgroundSync(context)
  assert.deepEqual(pushes.map(p => p.note), [second.id])
  await login(alice, true)
  assert.equal(store.paused, false)
  assert.deepEqual(store.notes(), [first])
  assert.equal(originalSession(), false)
  assert.equal(store.workspace(), undefined)
  store.setPaused(false)
  expired = 403
  await store.sync()
  assert.match(store.status, /过期/)
  assert.equal(store.pending, 1)
  expired = 0
  await login(alice)
  let stop = false
  beforeAck = () => { stop = true }
  await assert.rejects(backgroundSync(context, () => stop))
  beforeAck = undefined
  assert.equal(store.pending, 1)
  await store.sync()
  assert.deepEqual(pushes.map(p => [p.id, p.note]), [[bob, second.id], [alice, first.id], [alice, first.id]])
  assert.equal(pushes[1].opId, pushes[2].opId)
  assert.equal(store.pending, 0)
  const notices = []
  store.notice = message => notices.push(message)
  revokeFails = true
  await store.logout()
  assert.deepEqual(notices, ['已退出本机，暂时无法通知服务器'])
  assert.deepEqual(store.notes(), [local])
  assert.deepEqual(revoked, [alice, bob, alice])
  assert.equal(vault.size, 0)
  await store.login()
  assert.equal(browser.searchParams.get('switch'), '1')
  // Cancelling the browser keeps local notes visible and the next login explicit.
  await store.login()
  assert.equal(browser.searchParams.get('switch'), '1')
  assert.deepEqual(store.notes(), [local])
  await store.logout()
  assert.equal(vault.size, 0)
})
