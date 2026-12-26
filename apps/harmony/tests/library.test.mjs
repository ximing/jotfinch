import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import { storageRuntime, openDb } from './storage-runtime.mjs'

const { Journal, backfillIndex, makeNote, makeBlock, targetOf } = storageRuntime()
const all = { section: 'all', folder: '', tasks: false, query: '' }
const tasks = { ...all, tasks: true }
const js = stripTypeScriptTypes(readFileSync(new URL('../entry/src/main/ets/pages/CardSource.ets', import.meta.url),
  'utf8').replace(/^import .*$/gm, ''))
const { CardSource } = await import('data:text/javascript;base64,' + Buffer.from(js).toString('base64'))

function note(label, time, folder = '') {
  return { ...makeNote(folder), updatedAt: time, rev: 1, blocks: [makeBlock('title', label), makeBlock('check', '拿钥匙')] }
}

test('an interrupted upgrade resumes, then scrolling, counts and search never read rich bodies', async t => {
  const db = openDb()
  t.after(() => db.close())
  const j = new Journal(db, 'alice')
  const ids = []
  const count = 2048
  for (let i = 0; i < count; i++) {
    const n = note('备忘' + i, i, i % 2 ? '生活' : '阅读')
    ids.push(n.id)
    db.executeSync("INSERT INTO notes VALUES (?,?,?,'','',0,0,?,0,?)",
      ['alice', n.id, JSON.stringify(n), n.folder, n.updatedAt])
  }
  db.executeSync("CREATE TRIGGER fail BEFORE INSERT ON cards WHEN NEW.stamp=74 BEGIN SELECT RAISE(ABORT,'disk'); END")
  await assert.rejects(backfillIndex(db), /索引/)
  assert.equal(j.library.counts().all, 48)
  db.executeSync('DROP TRIGGER fail')
  await backfillIndex(db)
  await backfillIndex(db)
  const query = db.querySqlSync
  let pages = 0
  db.querySqlSync = (sql, args) => {
    assert.doesNotMatch(sql, /\b(body|notes)\b/i)
    if (sql.includes(' LIMIT ')) {
      assert.equal(args.at(-2), 48)
      pages++
    }
    return query(sql, args)
  }
  assert.equal(j.library.counts().all, count)
  assert.equal(j.library.counts().folders.find(f => f.name === '阅读').count, 1024)
  assert.deepEqual(j.library.matches(tasks), { total: count, remaining: count })
  assert.deepEqual(j.library.matches({ ...all, query: '备忘2047' }), { total: 1, remaining: 0 })
  assert.deepEqual(j.library.live(ids.concat('stale')), ids)
  const list = new CardSource()
  let updates = 0
  const listener = { onDataReloaded() { updates++ } }
  list.registerDataChangeListener(listener)
  list.registerDataChangeListener(listener)
  list.reload(j.library, all, count)
  assert.equal(list.totalCount(), count)
  assert.equal(pages, 0)
  assert.equal(list.getData(0).id, ids.at(-1))
  assert.equal(list.getData(47).id, ids.at(-48))
  assert.equal(pages, 1)
  assert.equal(list.getData(2047).id, ids[0])
  assert.equal(pages, 2)
  for (let i = 1; i <= 5; i++) assert.equal(list.getData(48 * i).id, ids[count - 1 - 48 * i])
  list.getData(0)
  assert.equal(pages, 8)
  list.unregisterDataChangeListener(listener)
  list.reload(j.library, tasks, count)
  assert.equal(updates, 1)
  assert.equal(list.getData(0).task, true)
})

test('all writes update only their account and rollback the card, task and body together', t => {
  const db = openDb()
  t.after(() => db.close())
  const a = new Journal(db, 'a'), b = new Journal(db, 'b')
  const first = note('初稿', 50)
  const second = { ...note('草案', 42), id: first.id }
  a.pull({ cursor: 1, more: false, notes: [first] })
  b.pull({ cursor: 1, more: false, notes: [second] })
  const query = { ...all, query: '100%_Á' }
  const changed = structuredClone(first)
  changed.blocks.push(makeBlock('text', 'x'.repeat(700) + '100%_á'))
  const edited = a.save(changed, true)
  const result = a.library.rows(query, 0, 48)
  assert.equal(result.length, 1)
  assert.match(result[0].summary, /100%_á/)
  assert.equal(targetOf(edited, result[0], query.query), changed.blocks[2].id)
  assert.equal(b.library.matches(query).total, 0)
  assert.deepEqual(a.library.matches({ ...tasks, query: '初稿' }), { total: 1, remaining: 1 })
  a.editFolder('', 'Read')
  a.move([first.id], 'Read')
  a.editFolder('Read', 'Book')
  assert.equal(a.library.rows({ ...all, query: 'boOK' }, 0, 1)[0].folder, 'Book')
  a.ack(first.id, a.freeze(first.id), { ...first, rev: 2, deleted: true }, true)
  assert.equal(a.library.counts().trash, 1)
  assert.equal(a.library.matches(tasks).total, 1)
  const fork = a.library.rows(all, 0, 1)[0]
  assert.match(fork.title, /冲突副本/)
  assert.equal(b.library.rows(all, 0, 1)[0].title, '草案')
  db.executeSync("CREATE TRIGGER fail BEFORE INSERT ON cards BEGIN SELECT RAISE(ABORT,'disk'); END")
  assert.throws(() => a.save({ ...a.note(fork.id), deleted: true }, true), /写入失败/)
  assert.equal(a.library.counts().all, 1)
  assert.equal(a.library.matches(tasks).total, 1)
  assert.equal(a.note(fork.id).deleted, false)
  assert.deepEqual(a.library.exportIds(), [fork.id])
})

test('writing the visible checkbox intention is idempotent across concurrent edits and moved blocks', t => {
  const db = openDb()
  t.after(() => db.close())
  const j = new Journal(db, 'local')
  const n = j.save({ ...note('购物', 5), rev: 0 }, false)
  const [row] = j.library.rows(tasks, 0, 1)
  const remote = structuredClone(n)
  remote.blocks[1].checked = true
  remote.blocks[1].runs[0].text = '新内容'
  remote.blocks.splice(1, 0, makeBlock('check', '新待办'))
  const concurrent = j.save(remote, false)
  assert.equal(j.checkTask(row.id, row.target, !row.checked), true)
  assert.deepEqual(j.note(n.id), concurrent)
  assert.equal(j.checkTask(row.id, row.target, false), true)
  assert.equal(j.note(n.id).blocks[2].checked, false)
  assert.equal(j.note(n.id).blocks[2].runs[0].text, '新内容')
  assert.equal(j.checkTask(n.id, n.blocks[0].id, true), false)
  j.save({ ...j.note(n.id), deleted: true }, true)
  assert.equal(j.checkTask(row.id, row.target, true), false)
})

test('editing one row of a 500-item checklist leaves unrelated task and image rows alone', t => {
  const db = openDb()
  t.after(() => db.close())
  const j = new Journal(db, 'a')
  const pictureId = storageRuntime().uuid()
  j.stageImage(pictureId, 'image/png')
  const body = [makeBlock('title', '行李'), { ...makeBlock('image'), attachmentId: pictureId }]
  for (let index = 0; index < 500; index++) body.push(makeBlock('check', '任务' + index))
  const saved = j.save({ ...makeNote(), blocks: body }, false)
  const write = db.executeSync, affected = []
  db.executeSync = (sql, args) => {
    if (/\b(tasks|media|words)\b/.test(sql)) affected.push(sql)
    return write(sql, args)
  }
  const title = structuredClone(saved)
  title.blocks[0].runs[0].text += '单'
  j.save(title, false)
  assert.equal(affected.length, 1)
  assert.match(affected[0], /INTO words/)
  affected.length = 0
  assert.ok(j.checkTask(saved.id, body[110].id, true))
  assert.equal(affected.length, 1)
  assert.match(affected[0], /INTO tasks/)
  assert.deepEqual(j.library.matches(tasks), { total: 500, remaining: 499 })
  const current = j.note(saved.id)
  current.blocks[110].type = 'text'
  current.blocks[110].checked = false
  current.blocks[111].runs = []
  j.save(current, false)
  assert.deepEqual(j.library.matches(tasks), { total: 498, remaining: 498 })
  assert.equal(j.library.matches({ ...all, query: '任务108' }).total, 1)
})

test('a failed page read is inert, reports once and recovers on the next library refresh', async () => {
  const list = new CardSource()
  let reports = 0
  let calls = 0
  list.failed = () => reports++
  list.reload({ rows() { calls++; throw Error('disk') } }, all, 20)
  assert.equal(list.getData(0).id, '')
  assert.equal(list.getData(7).id, '')
  await new Promise(resolve => setTimeout(resolve, 5))
  assert.equal(calls, 1)
  assert.equal(reports, 1)
  list.reload({ rows: () => [{ id: 'recovered' }] }, all, 1)
  assert.equal(list.getData(0).id, 'recovered')
})
