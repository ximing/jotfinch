// Run after the server build. Fastify injects every request in memory. Neither
// production credentials nor a listening socket are needed for these checks.
import assert from 'node:assert/strict'
import test from 'node:test'
import { randomUUID } from 'node:crypto'
import { createRequire } from 'node:module'
import { execFileSync } from 'node:child_process'
import { fileURLToPath, pathToFileURL } from 'node:url'
import * as fs from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { buildApp } from '../../server/dist/app.js'
import { legacy } from '../../server/dist/store.js'
import { note as serverNote } from '../../server/dist/model.js'
import { openDb, storageRuntime, keychain } from './storage-runtime.mjs'

const kit = storageRuntime()
const origin = 'https://jotfinch.test'
const account = { ...legacy, server: origin }
const fixture = JSON.parse(fs.readFileSync(new URL('../../../docs/fixtures/rich-note.json', import.meta.url)))

// Only replace OS boundaries. URL construction, envelope handling, image
// validation, cursors, retries and conflict handling come from the ArkTS client.
function transport(inject, overrides = {}, adapters = {}) {
  const files = {
    ...fs, OpenMode: { READ_ONLY: fs.constants.O_RDONLY, WRITE_ONLY: fs.constants.O_WRONLY,
      CREATE: fs.constants.O_CREAT, TRUNC: fs.constants.O_TRUNC },
    openSync: (p, flags) => ({ fd: fs.openSync(p, flags) }),
    closeSync: file => fs.closeSync(file.fd ?? file),
    readSync: (fd, bytes) => fs.readSync(fd, new Uint8Array(bytes)),
    writeSync: (fd, bytes) => fs.writeSync(fd, new Uint8Array(bytes)),
    statSync: fs.fstatSync, accessSync: fs.existsSync,
    open: async (p, flags) => ({ fd: fs.openSync(p, flags) }),
    close: async file => fs.closeSync(file.fd ?? file),
    read: async (fd, bytes) => fs.readSync(fd, new Uint8Array(bytes)),
    write: async (fd, bytes) => fs.writeSync(fd, bytes instanceof ArrayBuffer ? new Uint8Array(bytes) : bytes),
    fsync: async fd => fs.fsyncSync(fd),
    rename: async (oldPath, newPath) => fs.renameSync(oldPath, newPath),
    stat: async key => typeof key === 'string' ? fs.statSync(key) : fs.fstatSync(key),
    access: async p => fs.existsSync(p),
    unlink: async p => fs.unlinkSync(p),
    ...overrides
  }
  const http = {
    InterceptorType: { REDIRECTION: 1 },
    RequestMethod: { PUT: 'PUT', POST: 'POST', GET: 'GET' },
    HttpDataType: { STRING: 1, ARRAY_BUFFER: 2 },
    HttpInterceptorChain: class { addChain() { return true } apply() { return true } },
    createHttp() { return { destroy() {}, request: inject } }
  }
  kit.installNativeAdapters({ http, fs: files, ...adapters })
  return kit
}

async function service(t) {
  const key = randomUUID()
  const objects = new Map()
  const api = await buildApp({ key, sqlite: ':memory:', origin }, undefined, {
    async put(meta, bytes) { objects.set(meta.id, { bytes, type: meta.contentType }) },
    async get(id) { return objects.get(id) },
    close() {}
  })
  t.after(() => api.close())
  return { key, api }
}

test('two profiles sync via Jotfinch API, retry a lost receipt, merge independent edits and preserve conflicts', async t => {
  const { key, api } = await service(t)
  const temp = fs.mkdtempSync(join(tmpdir(), 'finch-sync-'))
  const left = openDb(), right = openDb()
  t.after(() => {
    left.close()
    right.close()
    fs.rmSync(temp, { recursive: true, force: true })
  })
  const aDir = join(temp, 'a'), bDir = join(temp, 'b')
  fs.mkdirSync(aDir)
  fs.mkdirSync(bDir)
  const posts = []
  let loseFirst = true
  let offlineMedia = true
  const { Network, accountSpace } = transport(async (href, opts) => {
    const url = new URL(href)
    assert.equal(url.origin, origin)
    if (url.pathname.startsWith('/api/media/')) {
      assert.equal(opts.header.Authorization, undefined)
      if (offlineMedia) throw Error('附件存储暂不可用')
    } else {
      assert.equal(opts.header['X-Jotfinch-User'], account.id)
    }
    const payload = opts.extraData instanceof ArrayBuffer ? Buffer.from(opts.extraData) : opts.extraData
    const res = await api.inject({ method: opts.method, url: url.pathname + url.search, headers: opts.header, payload })
    if (url.pathname === '/api/notes') {
      posts.push(payload)
      if (loseFirst) {
        loseFirst = false
        assert.equal(res.statusCode, 200)
        throw Error('offline after commit')
      }
    }
    return { responseCode: res.statusCode, result: opts.expectDataType === 2 ?
      Uint8Array.from(res.rawPayload).buffer : res.body }
  })
  const space = accountSpace(account)
  const a = new kit.Journal(left, space), b = new kit.Journal(right, space)
  const net = new Network(account, key)
  const push = () => net.sync(a, aDir, () => {})
  const pull = () => net.sync(b, bDir, () => {})
  const n = structuredClone(fixture)
  n.rev = 0
  const image = n.blocks.find(block => block.type === 'image').attachmentId
  const bytes = Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/a2kAAAAASUVORK5CYII=', 'base64')
  fs.writeFileSync(join(aDir, image), bytes)
  a.stageImage(image, 'image/png')
  a.save(n, false)
  await assert.rejects(push, /网络请求未完成/)
  assert.equal(a.cursor(), 0)
  assert.equal(await push(), false)
  assert.equal(posts[0], posts[1])
  assert.equal(a.pending(), 1)
  assert.equal(a.cursor(), 1)
  assert.equal(await pull(), false)
  assert.deepEqual(b.note(n.id).blocks, n.blocks)
  assert.ok(!fs.existsSync(join(bDir, image)))

  // A failed object upload must not block subsequent edits or require a new
  // note revision to trigger the eventual download on the other device.
  const edited = a.note(n.id)
  edited.blocks.push(kit.makeBlock('text', '图片等待上传期间的正文'))
  a.save(edited, false)
  assert.equal(await push(), false)
  assert.equal(await pull(), false)
  assert.deepEqual(b.note(n.id).blocks, edited.blocks)
  const cursor = b.cursor()
  offlineMedia = false
  assert.ok(await push())
  assert.ok(await pull())
  assert.equal(b.cursor(), cursor)
  assert.equal(a.pending(), 0)
  assert.equal(b.pending(), 0)
  assert.deepEqual(fs.readFileSync(join(bDir, image)), bytes)
  function change(db, fn) {
    const current = db.note(n.id)
    fn(current.blocks)
    db.save(current, false)
  }
  change(a, blocks => { blocks[6].checked = true })
  change(b, blocks => { blocks[6].runs[0].text = '两条内胎' })
  await push()
  await pull()
  await push()
  assert.equal(a.note(n.id).blocks[6].runs[0].text, '两条内胎')
  assert.equal(a.note(n.id).blocks[6].checked, true)
  change(a, blocks => { blocks[0].runs[0].text = '沿河' })
  change(b, blocks => { blocks[0].runs[0].text = '进山' })
  await push()
  await pull()
  await pull()
  await push()
  const titles = a.notes().map(note => note.blocks.map(b => b.runs.map(r => r.text).join('')).join(' '))
  assert.equal(titles.length, 2)
  assert.ok(titles.some(s => s.includes('进山')))
  assert.ok(titles.some(s => s.includes('沿河')))
  assert.equal(a.cursor(), b.cursor())
  assert.equal(b.pending(), 0)
  const fork = new kit.Journal(right, space).takeConflicts().get(n.id)
  assert.ok(fork)
  assert.match(b.note(fork).blocks[0].runs.map(r => r.text).join(''), /冲突副本.*进山/)
  assert.equal(a.takeConflicts().size, 0)
  assert.equal(b.takeConflicts().size, 0)
})

test('staged images rollback in their original space, committed files survive cleanup and a partial write', async t => {
  const dir = fs.mkdtempSync(join(tmpdir(), 'finch-images-'))
  const db = openDb()
  t.after(() => { db.close(); fs.rmSync(dir, { recursive: true, force: true }) })
  const { Journal, ImageBatch, makeBlock, makeNote } = transport(() => assert.fail('unexpected network'))
  const png = Uint8Array.from(Buffer.from('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/a2kAAAAASUVORK5CYII=', 'base64')).buffer
  for (const space of ['local', 'account-A']) {
    const j = new Journal(db, space)
    let valid = true
    const batch = new ImageBatch(j, dir, () => valid)
    const id = await batch.stage(png, 'image/png')
    assert.equal(j.pending(), 0)
    assert.ok(fs.existsSync(join(dir, id)))
    await assert.rejects(batch.stage(new ArrayBuffer(12), 'image/png'), /无效/)
    valid = false
    await assert.rejects(batch.stage(png, 'image/png'), /账号/)
    batch.rollback()
    assert.ok(!fs.existsSync(join(dir, id)))
    assert.deepEqual(j.staged(), [])
    valid = true
    const keep = new ImageBatch(j, dir, () => true)
    const original = await keep.stage(png, 'image/png')
    const image = { ...makeBlock('image'), attachmentId: original }
    j.save({ ...makeNote(), blocks: [image] }, false)
    assert.equal(j.pending(), space === 'local' ? 0 : 2)
    assert.deepEqual(j.staged(), [])
    keep.rollback()
    assert.deepEqual(fs.readFileSync(join(dir, original)), Buffer.from(png))
    const broken = new ImageBatch(j, dir, () => true)
    const staged = await broken.stage(png, 'image/png')
    db.executeSync("CREATE TRIGGER full BEFORE INSERT ON cards BEGIN SELECT RAISE(ABORT,'full'); END")
    assert.throws(() => j.save({ ...makeNote(), blocks: [{ ...image, attachmentId: staged }] }, false), /写入失败/)
    db.executeSync('DROP TRIGGER full')
    broken.rollback()
    assert.equal(fs.existsSync(join(dir, staged)), false)
    assert.equal(j.mime(staged), '')
    assert.ok(fs.existsSync(join(dir, original)))
  }
  const originals = fs.readdirSync(dir)
  assert.equal(originals.length, 2)
  transport(() => assert.fail('unexpected network'), {
    write: async (fd, data) => fs.writeSync(fd, new Uint8Array(data, 0, data.byteLength - 1))
  })
  const journal = new Journal(db, 'local')
  const batch = new ImageBatch(journal, dir, () => true)
  await assert.rejects(batch.stage(png, 'image/png'), /写入不完整/)
  batch.rollback()
  assert.deepEqual(journal.staged(), [])
  assert.deepEqual(fs.readdirSync(dir), originals)
})

test('three stores recover offline edits, merge bold checklist items and keep a local edit against a deletion', async t => {
  const { api, key } = await service(t)
  const { Journal, Network, Unauthorized, accountSpace, makeNote, makeBlock } = transport(async (url, opts) => {
    const route = new URL(url)
    const res = await api.inject({
      method: opts.method, url: route.pathname + route.search, headers: opts.header, payload: opts.extraData
    })
    return { responseCode: res.statusCode, result: res.body }
  })
  const root = fs.mkdtempSync(join(tmpdir(), 'finch-offline-'))
  const space = accountSpace(account)
  const path = join(root, 'offline.db')
  let disk = openDb(path)
  const first = openDb(), third = openDb()
  t.after(() => {
    disk.close()
    first.close()
    third.close()
    fs.rmSync(root, { recursive: true, force: true })
  })
  const a = new Journal(first, space), c = new Journal(third, space)
  let b = new Journal(disk, space)
  const sync = (db, secret = key) => new Network(account, secret).syncNotes(db, () => {})
  const egg = makeBlock('check', '鸡蛋')
  const milk = makeBlock('check', '牛奶')
  milk.runs[0].bold = true
  const start = a.save({ ...makeNote('购物'), blocks: [makeBlock('title', '周末购物清单'), egg, milk] }, false)
  const id = start.id
  await sync(a)
  await sync(b)
  const offline = b.note(id)
  offline.blocks.push(makeBlock('check', '咖啡'))
  b.save(offline, false)
  disk.close()
  disk = openDb(path)
  b = new Journal(disk, space)
  const tasks = { section: 'folder', folder: '购物', tasks: true, query: '' }
  assert.equal(b.pending(), 1)
  assert.equal(b.library.matches({ ...tasks, query: '咖啡' }).total, 1)
  await assert.rejects(sync(b, randomUUID()), Unauthorized)
  assert.equal(b.pending(), 1)
  assert.equal(a.checkTask(id, egg.id, true), true)
  await sync(a)
  await sync(b)
  await sync(c)
  const merged = c.note(id)
  assert.deepEqual(merged.blocks.slice(1).map(block => [block.runs[0].text, block.checked, block.runs[0].bold]),
    [['鸡蛋', true, false], ['牛奶', false, true], ['咖啡', false, false]])
  assert.deepEqual(c.library.matches(tasks), { total: 3, remaining: 2 })
  assert.equal(c.notes().length, 1)
  await sync(a)
  a.save({ ...a.note(id), deleted: true }, true)
  const edited = b.note(id)
  edited.blocks.push(makeBlock('text', '离线时加购面包'))
  b.save(edited, false)
  await sync(a)
  await sync(b)
  const copy = b.takeConflicts().get(id)
  assert.ok(copy)
  assert.equal(b.note(id).deleted, true)
  assert.equal(b.note(copy).deleted, false)
  await sync(b)
  await sync(b)
  await sync(c)
  await sync(a)
  for (const journal of [a, b, c]) {
    assert.equal(journal.cursor(), c.cursor())
    assert.equal(journal.pending(), 0)
    assert.equal(journal.notes().length, 2)
    assert.equal(journal.note(id).deleted, true)
    assert.equal(journal.library.counts().trash, 1)
    assert.deepEqual(journal.library.exportIds(), [copy])
    assert.equal(journal.library.rows({ ...tasks, tasks: false, query: '面包' }, 0, 5)[0].id, copy)
    assert.equal(journal.note(copy).blocks.at(-1).runs[0].text, '离线时加购面包')
  }
})

// Exercise the deployed native flow end to end. Only the external issuer,
// system browser, vault and device HTTP API are replaced, all in memory.
test('Harmony login uses the mobile OIDC callback, isolated workspace and revocable server session', async t => {
  const requireServer = createRequire(fs.realpathSync(new URL('../../server/dist/app.js', import.meta.url)))
  const { exportJWK, generateKeyPair, SignJWT } = requireServer('jose')
  const { publicKey, privateKey } = await generateKeyPair('RS256')
  const jwk = { ...await exportJWK(publicKey), kid: 'test', alg: 'RS256', use: 'sig' }
  const issuer = 'https://identity.test/realm'
  const clientId = 'test-mobile'
  const redirectUri = origin + '/api/auth/oidc/callback'
  const audience = 'test-api'
  const clientSecret = randomUUID()
  const db = openDb()
  const vault = new Map()
  let authorization, startUrl, bearer
  const previous = globalThis.fetch
  t.after(() => { globalThis.fetch = previous; db.close() })
  globalThis.fetch = async (url, opts) => {
    const href = String(url)
    if (href === issuer + '/.well-known/openid-configuration') return Response.json({
      issuer, authorization_endpoint: issuer + '/authorize', token_endpoint: issuer + '/token', jwks_uri: issuer + '/keys'
    })
    if (href === issuer + '/keys') return Response.json({ keys: [jwk] })
    assert.equal(href, issuer + '/token')
    const fields = new URLSearchParams(opts.body)
    assert.equal(fields.get('client_id'), clientId)
    assert.equal(fields.get('client_secret'), clientSecret)
    assert.equal(fields.get('redirect_uri'), redirectUri)
    assert.equal(kit.digest(fields.get('code_verifier')), authorization.get('code_challenge'))
    const sign = (aud, fields) => new SignJWT({ sub: 'finch', azp: clientId, ...fields })
      .setProtectedHeader({ alg: 'RS256', kid: 'test' }).setIssuer(issuer).setAudience(aud)
      .setIssuedAt().setExpirationTime('2m').sign(privateKey)
    return Response.json({
      id_token: await sign(clientId, { nonce: authorization.get('nonce'), name: '小雀', email: 'finch@example.test' }),
      access_token: await sign(audience, {})
    })
  }
  const api = await buildApp({ origin, sqlite: ':memory:',
    oidc: { issuer, clientId, redirectUri, audience, clientSecret, sessionSecret: randomUUID() } })
  t.after(() => api.close())
  transport(async (url, opts) => {
    const parsed = new URL(url)
    assert.equal(parsed.origin, origin)
    if (parsed.pathname === '/api/auth/native-exchange') assert.equal(opts.header.Authorization, undefined)
    else bearer = opts.header.Authorization
    const result = await api.inject({
      url: parsed.pathname + parsed.search, headers: opts.header, method: opts.method, payload: opts.extraData
    })
    return { responseCode: result.statusCode, result: result.body }
  }, { accessSync: () => true }, {
    asset: keychain(vault),
    relationalStore: { SecurityLevel: {}, getRdbStore: async () => db }
  })
  const client = kit.storeFor({ filesDir: '/private', openLink: async uri => { startUrl = new URL(uri) } })
  await client.ready()
  const local = client.save({ ...kit.makeNote(), blocks: [kit.makeBlock('title', '仅存本机')] })
  await client.login(false, origin)
  assert.equal(startUrl.origin, origin)
  assert.equal(startUrl.searchParams.get('client'), 'android')
  const start = await api.inject(startUrl.pathname + startUrl.search)
  assert.equal(start.statusCode, 303)
  authorization = new URL(start.headers.location).searchParams
  assert.equal(authorization.get('redirect_uri'), redirectUri)
  const finish = await api.inject({
    url: '/api/auth/oidc/callback?state=' + authorization.get('state') + '&code=' + randomUUID(),
    cookies: Object.fromEntries(start.cookies.map(c => [c.name, c.value]))
  })
  const callback = finish.headers.location
  assert.ok(callback.startsWith('jotfinch://auth/callback?'))
  assert.ok(new URL(callback).searchParams.has('code'))
  await client.callback(callback)
  await assert.rejects(client.callback(callback), /重新登录/)
  assert.equal(client.user, '小雀 · finch@example.test')
  assert.notEqual(client.space, 'local')
  assert.deepEqual(client.notes(), [])
  const personal = client.save({ ...kit.makeNote(), blocks: [kit.makeBlock('title', '同步给自己')] })
  await client.sync()
  assert.equal(client.pending, 0)
  assert.equal(client.note(personal.id).rev, 1)
  assert.ok(bearer)
  const me = () => api.inject({ url: '/api/auth/me', headers: { authorization: bearer } })
  assert.equal((await me()).statusCode, 200)
  await client.logout()
  assert.deepEqual(client.notes(), [local])
  assert.equal((await me()).statusCode, 401)
  assert.equal(vault.size, 0)
  await client.login(false, origin)
  const choice = await api.inject(startUrl.pathname + startUrl.search)
  assert.equal(choice.statusCode, 200)
  assert.match(choice.body, /继续使用当前统一账号/)
  await client.logout()
})

// Host zip/unzip replace the native compressor. Verify the real file tree and
// bytes assembled by the app without touching a user's picker or clipboard.
test('share two originals, read through a clipboard cache URI, save a copy and unzip the Markdown export', async t => {
  const dir = fs.mkdtempSync(join(tmpdir(), 'finch-export-'))
  const db = openDb()
  t.after(() => { db.close(); fs.rmSync(dir, { recursive: true, force: true }) })
  const files = new Map(['phone', 'small'].map(name => [
    'file://docs/' + name + '.jpg', fileURLToPath(new URL('../docs/' + name + '.jpg', import.meta.url))
  ]))
  const originals = [...files.values()].map(path => fs.readFileSync(path))
  const cacheDir = join(dir, 'cache')
  const dst = join(dir, 'document')
  let clipboard
  const context = { filesDir: dir, cacheDir }
  transport(() => assert.fail('unexpected network'), {
    mkdirSync: (p, recursive) => fs.mkdirSync(p, { recursive }),
    mkdir: (p, recursive = false) => fs.promises.mkdir(p, { recursive }),
    listFile: fs.promises.readdir,
    rmdir: p => fs.promises.rm(p, { recursive: true }),
    open: async (uri, flags) => ({ fd: fs.openSync(files.get(uri) ?? uri, flags) }),
    close: async file => fs.closeSync(file.fd),
    stat: async key => typeof key === 'string' ? fs.statSync(key) : fs.fstatSync(key),
    read: async (fd, data) => fs.readSync(fd, new Uint8Array(data)),
    copyFile: async (path, out) => {
      if (typeof out === 'number') fs.writeFileSync(out, fs.readFileSync(path))
      else fs.copyFileSync(path, out)
    }
  }, {
    systemShare: { getSharedData: async want => ({ getRecords: () => want.records }) },
    image: { createImageSource: () => ({
      getImageInfo: async () => ({ mimeType: 'image/jpeg', size: { width: 720, height: 1560 } }),
      createPixelMap: async () => ({ release() {} }), release() {}
    }) },
    picker: { DocumentViewPicker: class { async save() { fs.writeFileSync(dst, ''); return [dst] } } },
    pasteboard: {
      ShareOption: { LOCALDEVICE: 'local' },
      createData: (_, uri) => ({
        uri, getProperty: () => ({}), setProperty(property) { this.property = property }
      }),
      getSystemPasteboard: () => ({ setData: async data => { clipboard = data } })
    },
    fileUri: { getUriFromPath: p => pathToFileURL(p).href },
    zlib: { compressFile: async (cwd, out) => execFileSync('zip', ['-q', '-r', out, '.'], { cwd }) }
  })
  const store = new kit.Store(context, db)
  const draft = await kit.readShare({ records: [
    { utd: 'general.plain-text', title: '旅行图册', content: '分享两张原图' },
    ...[...files.keys()].map(uri => ({ utd: 'general.image', uri }))
  ] })
  assert.deepEqual(store.notes(), [])
  const note = await kit.appendShare(store, '', '', draft)
  const paths = note.blocks.filter(b => b.attachmentId).map(b => store.imagePath(b.attachmentId))
  assert.equal(new Set(paths).size, 2)
  for (let i = 0; i < 2; i++) assert.deepEqual(fs.readFileSync(paths[i]), originals[i])
  await kit.copyPhoto(context, paths[0], store.sessionValid())
  assert.equal(clipboard.property.shareOption, 'local')
  assert.equal(fileURLToPath(clipboard.uri).startsWith(join(cacheDir, 'clipboard') + '/'), true)
  assert.deepEqual(fs.readFileSync(new URL(clipboard.uri)), originals[0])
  await kit.savePhoto(context, paths[1], store.sessionValid())
  assert.deepEqual(fs.readFileSync(dst), originals[1])
  await kit.exportZip(context, store, store.library.exportIds())
  const contents = join(dir, 'out')
  execFileSync('unzip', ['-q', dst, '-d', contents])
  const names = fs.readdirSync(contents)
  assert.equal(names.length, 2)
  assert.ok(names.includes('images'))
  const text = fs.readFileSync(join(contents, names.find(s => s.endsWith('.md'))), 'utf8')
  assert.match(text, /^# 旅行图册\n\n分享两张原图/)
  assert.equal(fs.readdirSync(join(contents, 'images')).length, 2)
  for (let i = 0; i < 2; i++) {
    const relative = 'images/picture-' + (i + 1) + '.jpg'
    assert.ok(text.includes('![图片](' + relative + ')'))
    assert.deepEqual(fs.readFileSync(join(contents, relative)), originals[i])
  }
  assert.deepEqual(fs.readdirSync(cacheDir), ['clipboard'])
})

test('at the server paragraph and run limits, a conflict never overflows or discards an original', t => {
  const db = openDb()
  t.after(() => db.close())
  const j = new kit.Journal(db, 'limits')
  const first = { ...kit.makeBlock('image'), attachmentId: randomUUID() }
  const blocks = [first]
  for (let i = 1; i < kit.MAX_BLOCKS; i++) blocks.push(kit.makeBlock())
  const before = j.save({ ...kit.makeNote(), blocks }, false)
  const remote = { ...kit.makeNote(), id: before.id, rev: 1 }
  const fork = j.ack(before.id, j.freeze(before.id), remote, true)
  const copy = j.note(fork)
  assert.equal(copy.blocks.length, kit.MAX_BLOCKS)
  assert.deepEqual(copy.blocks[0], first)
  assert.match(copy.blocks[1].runs[0].text, /冲突副本/)
  assert.equal(serverNote.parse(copy).id, fork)
  // One more keystroke can remove the last line before the view redirects.
  const after = j.save({ ...before, blocks: blocks.slice(0, -1) }, false, before)
  assert.equal(after.id, fork)
  assert.deepEqual(after.blocks[1], first)
  assert.equal(after.blocks.length, kit.MAX_BLOCKS)
  kit.validate(after)
  const images = { ...before, blocks: before.blocks.map(({ id }) => ({ ...first, id })) }
  const imageCopy = serverNote.parse(kit.conflictCopy(images))
  assert.notEqual(imageCopy.id, images.id)
  assert.equal(imageCopy.blocks.length, images.blocks.length)
  assert.ok(imageCopy.blocks.every((b, i) => b.id === images.blocks[i].id && b.attachmentId === first.attachmentId))
  const styled = kit.makeNote()
  styled.blocks[0].runs = Array.from({ length: 10000 }, (_, i) => ({ text: '页', bold: i % 2 === 0, size: 'm' }))
  const marked = serverNote.parse(kit.conflictCopy(styled))
  assert.equal(marked.blocks[0].runs.length, 10000)
  assert.equal(marked.blocks[0].runs[0].text, '冲突副本 · 页')
  assert.equal(styled.blocks[0].runs[0].text, '页')
})

function wire(t, key, app, calls = []) {
  const db = openDb()
  t.after(() => db.close())
  const journal = new kit.Journal(db, kit.accountSpace(account))
  const network = new kit.Network(account, key)
  transport(async (href, opts) => {
    const url = new URL(href)
    const res = await app().inject({ method: opts.method, url: url.pathname + url.search,
      headers: opts.header, payload: opts.extraData })
    calls.push({ path: url.pathname, status: res.statusCode, size: res.rawPayload.length })
    if (res.rawPayload.length > opts.maxLimit) throw Error('maxLimit')
    return { responseCode: res.statusCode, result: res.body }
  })
  return { journal, sync: () => network.syncNotes(journal, () => {}) }
}

test('large notes stay editable and deletable without duplicating the baseline', async t => {
  const { api, key } = await service(t)
  const calls = []
  const { journal, sync } = wire(t, key, () => api, calls)
  const note = journal.save({ ...kit.makeNote(), blocks: [kit.makeBlock('text', '一'.repeat(750000))] }, false)
  await sync()
  const edit = journal.note(note.id)
  edit.blocks[0].runs[0].text += '。'
  journal.save(edit, false)
  await sync()
  assert.equal(journal.pending(), 0)
  assert.equal(journal.note(note.id).rev, 2)
  journal.save({ ...journal.note(note.id), deleted: true }, true)
  await sync()
  assert.equal(journal.pending(), 0)
  const reader = wire(t, key, () => api)
  await reader.sync()
  assert.equal(reader.journal.note(note.id).deleted, true)
  assert.equal(reader.journal.note(note.id).rev, 3)
  journal.save({ ...journal.note(note.id), pinned: true, deleted: false }, true)
  await sync()
  await reader.sync()
  const restored = reader.journal.note(note.id)
  assert.equal(restored.rev, 4)
  assert.equal(restored.pinned, true)
  assert.equal(restored.deleted, false)
  assert.equal(restored.blocks[0].runs[0].text, edit.blocks[0].runs[0].text)
  assert.equal(journal.pending(), 0)
})

test('large sync pages respect a byte budget, keep the last cursor and drain all notes', async t => {
  const { api, key } = await service(t)
  const calls = []
  const { journal, sync } = wire(t, key, () => api, calls)
  for (let i = 0; i < 14; i++) {
    const n = { ...kit.makeNote(), blocks: [kit.makeBlock('text', '测试'.repeat(60000) + i)] }
    const res = await api.inject({ method: 'POST', url: '/api/notes',
      headers: { authorization: 'Bearer ' + key }, payload: { opId: randomUUID(), note: n } })
    assert.equal(res.statusCode, 200)
  }
  await sync()
  const pages = calls.filter(call => call.path === '/api/changes')
  assert.ok(pages.length > 1)
  assert.ok(pages.every(page => page.size <= 2 * 1024 * 1024))
  assert.equal(journal.cursor(), 14)
  assert.equal(journal.notes().length, 14)
})

test('a restored database can reuse and overtake the cursor without losing remote or offline work', async t => {
  const { api, key } = await service(t)
  const restored = await buildApp({ key, sqlite: ':memory:', origin })
  t.after(() => restored.close())
  let current = api
  const { journal, sync } = wire(t, key, () => current)
  const write = async (to, note) => {
    const res = await to.inject({ method: 'POST', url: '/api/notes',
      headers: { authorization: 'Bearer ' + key }, payload: { opId: randomUUID(), note } })
    assert.equal(res.statusCode, 200)
    return res.json().note
  }
  const shared = kit.makeNote()
  const base = await write(restored, shared)
  await write(api, shared)
  const old = await write(api, kit.makeNote())
  await write(api, kit.makeNote())
  await sync()
  assert.equal(journal.cursor(), 3)
  const pending = journal.save({ ...kit.makeNote(), blocks: [kit.makeBlock('text', '保留我')] }, false)
  journal.freeze(pending.id)
  await write(restored, { ...base, folder: '恢复后' })
  const reused = await write(restored, kit.makeNote())
  await write(restored, kit.makeNote())
  current = restored
  await sync()
  await sync()
  assert.equal(journal.note(shared.id).folder, '恢复后')
  assert.ok(journal.note(reused.id))
  assert.ok(journal.note(old.id))
  assert.equal(journal.note(pending.id).blocks[0].runs[0].text, '保留我')
  assert.equal(journal.pending(), 0)
  const reader = wire(t, key, () => current)
  await reader.sync()
  assert.ok(reader.journal.note(pending.id))
  assert.ok(reader.journal.note(old.id))
})

test('a backlog of thirty edits gives remote changes a turn every eight uploads', async t => {
  const { api, key } = await service(t)
  const calls = []
  const { journal, sync } = wire(t, key, () => api, calls)
  for (let i = 0; i < 30; i++) journal.save(kit.makeNote(), false)
  await sync()
  let written = 0
  const pulls = []
  for (const call of calls) {
    if (call.path === '/api/notes') written++
    if (call.path === '/api/changes') pulls.push(written)
  }
  assert.deepEqual(pulls, [8, 16, 24, 30])
  assert.equal(journal.cursor(), 30)
  assert.equal(journal.pending(), 0)
})

test('two transient write failures still allow pulls and retry both frozen operations verbatim', async t => {
  const { api, key } = await service(t)
  const remote = kit.makeNote()
  const seeded = await api.inject({ method: 'POST', url: '/api/notes',
    headers: { authorization: 'Bearer ' + key }, payload: { opId: randomUUID(), note: remote } })
  assert.equal(seeded.statusCode, 200)
  const attempts = []
  const unstable = {
    async inject(request) {
      const res = await api.inject(request)
      if (request.url !== '/api/notes') return res
      attempts.push(request.payload)
      // The server committed but the client only received a proxy error.
      if (attempts.length <= 2) return { statusCode: 503, rawPayload: Buffer.alloc(0), body: '' }
      return res
    }
  }
  const { journal, sync } = wire(t, key, () => unstable)
  journal.save(kit.makeNote(), false)
  journal.save(kit.makeNote(), false)
  await assert.rejects(sync(), /待重试/)
  assert.equal(journal.pending(), 2)
  assert.equal(journal.note(remote.id).rev, 1)
  assert.equal(journal.cursor(), 3)
  await sync()
  assert.deepEqual(attempts.slice(2), attempts.slice(0, 2))
  assert.equal(journal.pending(), 0)
  assert.equal(journal.cursor(), 3)
  assert.equal(journal.notes().length, 3)
})
