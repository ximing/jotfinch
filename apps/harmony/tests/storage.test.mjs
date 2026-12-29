import { test } from 'node:test'
import assert from 'node:assert/strict'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { mkdtempSync, rmSync, readFileSync } from 'node:fs'
import { storageRuntime, openDb } from './storage-runtime.mjs'

const { Journal, makeBlock, makeNote, uuid, validate, attemptFor, loginUrl, validatedCode, digest } = storageRuntime()
const rich = JSON.parse(readFileSync(process.env.JOTFINCH_FIXTURE || new URL('../../../docs/fixtures/rich-note.json', import.meta.url)))
function draft(title = '待整理的备忘') {
  return { ...makeNote(), blocks: [makeBlock('title', title)] }
}
function page(cursor, ...notes) {
  return { cursor, notes, more: false }
}
function setup(t) {
  const db = openDb()
  t.after(() => db.close())
  return new Journal(db, 'account-A')
}

test('PKCE S256 matches RFC 7636 and rejects forged, repeated and expired callback fields', () => {
  assert.equal(digest('dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk'), 'E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM')
  for (const invalid of ['http://a.example', 'https://a.example@b.example', 'https://a.example/path',
    'https://a.example?token=s', 'https://a.example#fragment', 'https://a.example:70000']) {
    assert.throws(() => attemptFor(invalid))
  }
  const attempt = attemptFor('https://A.example:8443/')
  const url = new URL(loginUrl(attempt, true))
  assert.equal(url.origin, 'https://a.example:8443')
  assert.equal(url.searchParams.get('switch'), '1')
  assert.equal(url.searchParams.get('challenge'), digest(attempt.verifier))
  assert.ok(!url.href.includes(attempt.verifier))
  const now = attempt.started
  const uri = 'jotfinch://auth/callback?code=abc_123&state=' + attempt.state
  assert.equal(validatedCode(attempt, uri, now), 'abc_123')
  for (const invalid of [uri + '&state=' + attempt.state, uri + '&code=other', uri + '#fragment',
    uri.replace('auth/', 'auth:123/'), uri.replace('callback', 'callback/'), uri + 'wrong']) {
    assert.equal(validatedCode(attempt, invalid, now), '')
  }
  assert.equal(validatedCode(attempt, uri, now + 600001), '')
  assert.equal(validatedCode(attempt, uri, now - 1), '')
})

test('local and account data are isolated, including folders, images, cursor and snapshots', t => {
  const db = openDb()
  t.after(() => db.close())
  const local = new Journal(db, 'local')
  const a = new Journal(db, 'a')
  const b = new Journal(db, 'b')
  const note = draft()
  local.save(note, false)
  local.save({ ...note, blocks: [makeBlock('text', '只存本机')] }, true)
  assert.equal(local.pending(), 0)
  assert.equal(local.history(note.id).length, 1)
  a.pull(page(1, rich))
  assert.deepEqual(a.note(rich.id), rich)
  assert.deepEqual(a.media(), [rich.blocks.find(block => block.type === 'image').attachmentId])
  assert.deepEqual(b.media(), [])
  assert.equal(local.cursor(), 0)
  assert.equal(a.history(note.id).length, 0)
  assert.equal(a.cursor(), 1)
  assert.equal(b.cursor(), 0)
  assert.deepEqual(b.notes(), [])
  assert.deepEqual(b.folders(), [])
  assert.deepEqual(local.folders(), [])
  assert.deepEqual(a.folders(), [rich.folder])
})

test('a failed pull rolls back earlier notes and attachment work as well as its cursor', t => {
  const j = setup(t)
  const bad = structuredClone(rich)
  bad.blocks[7].attachmentId = '../invalid'
  assert.throws(() => j.pull(page(2, rich, bad)))
  assert.deepEqual(j.notes(), [])
  assert.deepEqual(j.media(), [])
  assert.equal(j.cursor(), 0)
  j.pull(page(2, rich))
  assert.throws(() => j.pull(page(1)))
  assert.equal(j.cursor(), 2)
  const duplicate = structuredClone(rich)
  duplicate.blocks.push(duplicate.blocks[0])
  assert.throws(() => validate(duplicate))
})

test('a frozen request survives restart and its receipt cannot discard more recent keystrokes', t => {
  const dir = mkdtempSync(join(tmpdir(), 'jotfinch-test-'))
  t.after(() => rmSync(dir, { recursive: true, force: true }))
  const file = join(dir, 'local.db')
  const first = openDb(file)
  const a = new Journal(first, 'a')
  const original = a.save(draft(), false)
  const payload = a.freeze(original.id)
  assert.equal(JSON.parse(payload).base, undefined)
  first.close()
  const second = openDb(file)
  t.after(() => second.close())
  const b = new Journal(second, 'a')
  assert.equal(b.freeze(original.id), payload)
  const edited = b.save({ ...original, blocks: [makeBlock('title', '继续编辑')] }, false, original)
  const receipt = { ...original, pinned: true, rev: 1 }
  b.ack(original.id, payload, receipt, false)
  const current = b.note(original.id)
  assert.deepEqual(current.blocks, edited.blocks)
  assert.equal(current.rev, 1)
  assert.equal(current.pinned, true)
  assert.equal(b.pending(), 1)
  const next = b.freeze(original.id)
  assert.notEqual(JSON.parse(payload).opId, JSON.parse(next).opId)
  assert.deepEqual(JSON.parse(next).base, receipt)
  b.ack(original.id, payload, receipt, false)
  assert.equal(b.freeze(original.id), next)
  b.ack(original.id, next, { ...current, rev: 2 }, false)
  assert.equal(b.pending(), 0)
  assert.equal(b.cursor(), 0)
})

test('dirty edits survive pull and ambiguous changes become a distinct pending copy', t => {
  const j = setup(t)
  const remote = { ...draft(), rev: 1 }
  j.pull(page(1, remote))
  const local = j.save({ ...remote, blocks: [makeBlock('title', '本机修改')] }, false)
  const latest = { ...remote, rev: 2, deleted: true }
  j.pull(page(2, latest))
  assert.deepEqual(j.note(local.id), local)
  const payload = j.freeze(local.id)
  const fork = j.ack(local.id, payload, latest, true)
  assert.equal(j.ack(local.id, payload, latest, true), '')
  assert.deepEqual(j.note(local.id), latest)
  const copy = j.notes().find(note => note.id !== remote.id)
  assert.equal(copy.id, fork)
  assert.deepEqual([...j.takeConflicts()], [[local.id, fork]])
  assert.equal(j.takeConflicts().size, 0)
  assert.equal(copy.rev, 0)
  assert.equal(copy.deleted, false)
  assert.equal(copy.blocks[0].runs.map(run => run.text).join(''), '冲突副本 · 本机修改')
  assert.deepEqual(j.dirty(), [copy.id])
})

test('a stale editor merges independent checklist changes by block ID and forks competing text changes', t => {
  const j = setup(t)
  const base = { ...draft(), rev: 1, blocks: [makeBlock('check', '原文')] }
  j.pull(page(1, base))
  const remote = structuredClone(base)
  remote.rev++
  remote.blocks[0].checked = true
  j.pull(page(2, remote))
  const editor = structuredClone(base)
  editor.blocks[0].runs[0].text = '手机'
  const merged = j.save(editor, false, base)
  assert.equal(merged.id, base.id)
  assert.equal(merged.blocks[0].checked, true)
  assert.equal(merged.blocks[0].runs[0].text, '手机')
  editor.blocks[0].runs[0].text = '另一台设备'
  const copy = j.save(editor, false, base)
  assert.notEqual(copy.id, base.id)
  assert.deepEqual(j.note(base.id), merged)
})

test('a rejected payload blocks only that exact version, a later edit can retry', t => {
  const j = setup(t)
  const note = j.save(draft(), false)
  const payload = j.freeze(note.id)
  const newer = j.save({ ...note, pinned: true }, false)
  j.reject(note.id, payload)
  assert.deepEqual(j.blocked(), [])
  j.reject(note.id, j.freeze(note.id))
  assert.deepEqual(j.dirty(), [])
  assert.deepEqual(j.blocked(), [note.id])
  j.save({ ...newer, pinned: false }, false)
  assert.deepEqual(j.blocked(), [])
  assert.deepEqual(j.dirty(), [note.id])
})

test('moving, renaming, then restoring content keeps folder and pin and bounds history at 20', t => {
  const j = setup(t)
  const note = j.save(draft(), false)
  j.editFolder('', '记录')
  j.move([note.id], '记录')
  j.editFolder('记录', '归档')
  assert.deepEqual(j.folders(), ['归档'])
  assert.throws(() => j.editFolder('', '默认'))
  assert.throws(() => j.editFolder('', '归档'))
  let current = j.note(note.id)
  for (let i = 0; i < 26; i++) {
    current = j.save({ ...current, pinned: i > 15, blocks: [makeBlock('text', '版本 ' + i)] }, true)
  }
  const versions = j.history(note.id)
  assert.equal(versions.length, 20)
  const oldest = j.version(versions.at(-1))
  j.restore(versions.at(-1))
  const restored = j.note(note.id)
  assert.equal(restored.folder, '归档')
  assert.equal(restored.pinned, true)
  assert.deepEqual(restored.blocks, oldest.blocks)
  assert.deepEqual(j.version(j.history(note.id)[0]), current)
  assert.throws(() => j.restore(versions.at(-1)), /过期/)
  assert.deepEqual(j.note(note.id), restored)
  j.move([note.id], '')
  assert.deepEqual(j.folders(), ['归档'])
})

test('typing coalesces but a destructive edit takes its own snapshot', t => {
  const j = setup(t)
  let note = j.save(draft('正文已经足够长'), false)
  for (const letter of ' abc') {
    note.blocks[0].runs[0].text += letter
    note = j.save(note, false)
  }
  assert.equal(j.history(note.id).length, 1)
  note.blocks[0].runs[0].text = '正文'
  j.save(note, false)
  assert.equal(j.history(note.id).length, 2)
})

test('attachments only start uploading after insertion, history restores do not upload them twice', t => {
  const j = setup(t)
  const id = uuid()
  j.stageImage(id, 'image/jpeg')
  assert.deepEqual(j.media(), [])
  const image = { ...makeBlock('image'), attachmentId: id }
  const note = j.save({ ...draft(), blocks: [image] }, false)
  assert.deepEqual(j.media(), [id])
  assert.equal(j.mime(id), 'image/jpeg')
  j.complete(id)
  j.save({ ...note, blocks: [makeBlock('text')] }, false)
  j.restore(j.history(note.id)[0])
  assert.deepEqual(j.media(), [])
})

test('a final IME keystroke after a conflict continues the existing fork', t => {
  const j = setup(t)
  const before = j.save(draft('本机'), false)
  const remote = { ...before, blocks: [makeBlock('title', '另一端')], rev: 1 }
  const fork = j.ack(before.id, j.freeze(before.id), remote, true)
  const next = structuredClone(before)
  next.blocks[0].runs[0].text += '补字'
  const result = j.save(next, false, before)
  assert.equal(result.id, fork)
  assert.equal(result.blocks[0].runs.map(r => r.text).join(''), '冲突副本 · 本机补字')
  assert.deepEqual(j.note(remote.id), remote)
  assert.equal(j.takeConflicts().size, 0)
  assert.equal(j.notes().length, 2)
})

test('navigation can be recreated from disk with valid offsets and no document payload', t => {
  const dir = mkdtempSync(join(tmpdir(), 'finch-positions-'))
  t.after(() => rmSync(dir, { recursive: true, force: true }))
  const file = join(dir, 'state.db')
  const db = openDb(file), scope = 'account-A'
  const j = new Journal(db, scope)
  const n = j.save(draft('仅在正文中出现'), false)
  const state = {
    query: '检索词', section: 'folder', tasks: false, folder: '周末', drawer: true,
    selecting: true, selected: [n.id], first: 90, top: -21.5,
    editor: { id: n.id, start: 2, end: 4, scroll: 365.2 }
  }
  j.set('workspace', JSON.stringify(state))
  db.close()
  const next = openDb(file)
  t.after(() => next.close())
  const { readWorkspace } = storageRuntime()
  const record = new Journal(next, scope).get('workspace')
  assert.doesNotMatch(record, /仅在正文中出现/)
  assert.deepEqual(readWorkspace(record), state)
  assert.equal(readWorkspace(new Journal(next, 'local').get('workspace')), undefined)
  for (const invalid of ['', 'null', '{bad']) assert.equal(readWorkspace(invalid), undefined)
  const stale = readWorkspace(JSON.stringify({ ...state, section: 'trash', tasks: true, first: -1,
    top: 1e10, editor: { ...state.editor, end: -200, scroll: -35 } }))
  assert.deepEqual(stale.selected, [])
  assert.equal(stale.tasks, false)
  assert.equal(stale.folder, '')
  assert.equal(stale.first, 0)
  assert.equal(stale.top, 0)
  assert.equal(stale.editor.end, 2)
  assert.equal(stale.editor.scroll, 0)
})

test('history identifies the actual backup time and rechecks the version in its own space', t => {
  const db = openDb()
  t.after(() => db.close())
  const a = new Journal(db, 'a'), b = new Journal(db, 'b')
  const old = { ...draft('原版本'), updatedAt: 1000, rev: 1 }
  a.pull(page(1, old))
  const now = Date.now()
  a.save({ ...old, blocks: [makeBlock('title', '现版本')] }, true)
  const [item] = a.history(old.id)
  assert.ok(item.savedAt >= now && item.savedAt <= Date.now())
  assert.equal(item.title, '原版本')
  assert.deepEqual(a.version(item), old)
  assert.equal(b.version(item), undefined)
  assert.throws(() => b.restore(item), /过期/)
  assert.throws(() => a.restore({ ...item, id: uuid() }), /过期/)
  a.restore(item)
  assert.deepEqual(a.note(old.id).blocks, old.blocks)
  assert.equal(a.history(old.id)[0].title, '现版本')
})

test('share append uses the live body and aborts if the chosen target moved or was deleted', t => {
  const j = setup(t)
  j.editFolder('', '收件箱')
  const n = j.acceptShare('', '收件箱', [makeBlock('title', '初稿')])
  const update = j.save({ ...n, blocks: n.blocks.concat(makeBlock('text', '新段落')) }, false)
  const addition = makeBlock('text', '来自分享')
  const appended = j.acceptShare(n.id, '收件箱', [addition])
  assert.deepEqual(appended.blocks, [...update.blocks, addition])
  assert.deepEqual(j.version(j.history(n.id)[0]), update)
  j.move([n.id], '')
  assert.throws(() => j.acceptShare(n.id, '收件箱', [makeBlock()]), /更改/)
  j.save({ ...j.note(n.id), deleted: true }, true)
  assert.throws(() => j.acceptShare(n.id, '', [makeBlock()]), /更改/)
  assert.throws(() => j.acceptShare('', '已移除', [makeBlock()]), /更改/)
  assert.equal(j.notes().length, 1)
  assert.equal(j.note(n.id).deleted, true)
})

test('a reset can resume after restart without discarding a dirty fork or recreating unseen notes too early', t => {
  const dir = mkdtempSync(join(tmpdir(), 'jotfinch-restore-'))
  t.after(() => rmSync(dir, { recursive: true, force: true }))
  const file = join(dir, 'local.db')
  const db = openDb(file)
  const a = new Journal(db, 'a')
  const old = { ...draft('旧版'), rev: 1 }
  const intact = { ...draft('保留基线'), rev: 1 }
  const missing = { ...draft('仅旧库中存在'), rev: 4 }
  a.pull({ ...page(6, old, intact, missing), checkpoint: uuid() })
  const prior = a.position()
  a.save({ ...old, blocks: [makeBlock('title', '本机编辑')] }, false)
  a.freeze(old.id)
  a.save({ ...intact, pinned: true }, false)
  const payload = a.freeze(intact.id)
  const remote = { ...old, blocks: [makeBlock('title', '恢复后的另一版')] }
  a.pull({ ...page(1, remote), more: true, reset: true, checkpoint: uuid() }, prior)
  assert.equal(a.recovering(), true)
  assert.equal(a.dirty().includes(missing.id), false)
  db.close()
  const reopened = openDb(file)
  t.after(() => reopened.close())
  const b = new Journal(reopened, 'a')
  assert.equal(b.recovering(), true)
  b.pull({ ...page(7), checkpoint: uuid() }, prior)
  assert.equal(b.cursor(), 1)
  b.pull({ ...page(2, intact), checkpoint: uuid() }, b.position())
  assert.equal(b.recovering(), false)
  assert.deepEqual(b.note(old.id), remote)
  const fork = b.takeConflicts().get(old.id)
  assert.equal(b.note(fork).blocks[0].runs.at(-1).text, '本机编辑')
  assert.equal(b.freeze(intact.id), payload)
  assert.equal(JSON.parse(b.freeze(missing.id)).note.rev, 0)
  assert.equal(b.pending(), 3)
})

test('replaying a lost receipt after a pull cannot hide a newer edit from a different device', t => {
  const j = setup(t)
  const local = j.save(draft(), false)
  const payload = j.freeze(local.id)
  const receipt = { ...local, rev: 1 }
  const newer = { ...receipt, rev: 2, folder: '另一台设备' }
  j.pull(page(2, newer))
  assert.equal(j.freeze(local.id), payload)
  j.ack(local.id, payload, receipt, false)
  assert.deepEqual(j.note(local.id), newer)
  assert.equal(j.pending(), 0)
})

test('a conflict marker cannot push a valid note over the four MiB limit', t => {
  const j = setup(t)
  const note = { ...draft('x'), updatedAt: Date.now() }
  note.blocks[0].runs[0].text += 'x'.repeat(4 * 1024 * 1024 - Buffer.byteLength(JSON.stringify(note)) - 1)
  j.save(note, false)
  const remote = { ...note, rev: 1, blocks: [makeBlock('title', '不同内容')] }
  const fork = j.ack(note.id, j.freeze(note.id), remote, true)
  assert.equal(j.note(fork).blocks[0].runs[0].text.length, note.blocks[0].runs[0].text.length)
  assert.equal(j.pending(), 1)
})
