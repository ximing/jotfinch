import test, { after } from 'node:test'
import { storageRuntime, openDb } from './storage-runtime.mjs'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'

const source = new URL('../entry/src/main/ets/pages/Library.ets', import.meta.url)
const js = stripTypeScriptTypes(readFileSync(source, 'utf8').replace(/^import .+$/m, ''))
const { dateTime, savedTime, panes, dialogArea, drawerWidth, drawerTarget, marked, tint, folderError } = await import(
  'data:text/javascript;base64,' + Buffer.from(js).toString('base64'))
const block = (id, type, text, checked = false) => ({ id, type, checked, runs: [{ text }] })
const note = (id, folder, blocks, pinned = false, deleted = false, updatedAt = 0) =>
  ({ id, folder, blocks, pinned, deleted, updatedAt })
const sample = [
  note('a', '骑行', [
    block('t', 'title', '周末骑行'),
    { id: 'b', type: 'text', runs: [{ text: 'Meet ' }, { text: 'at 8:30', bold: true }] },
    block('c', 'check', '打气', true), block('d', 'check', '补水'), block('empty', 'check', '  ')
  ], true),
  note('b', '', [block('f', 'check', '给车灯充电')], false, false, 2),
  note('c', '骑行', [block('g', 'check', '保养自行车')], true, true)
]
const db = openDb()
after(() => db.close())
const { LibraryIndex, targetOf } = storageRuntime()
const index = new LibraryIndex(db, 'test')
sample.forEach(note => index.put(note))
db.executeSync("INSERT INTO folders VALUES ('test','Blog')")
const rows = (section = 'all', folder = '', tasks = false, query = '') =>
  index.rows({ section, folder, tasks, query }, 0, 48)

test('narrow, unfolded and tablet panes reserve usable space for the editor', () => {
  for (const width of [280, 320, 360, 430, 659, 660, 760, 1039, 1040, 1280, 1600]) {
    const p = panes(width, 700, 0, 0, 0, 0)
    assert.equal(p.split, width >= 660)
    assert.equal(p.side > 0, width >= 1040)
    if (p.split) assert.ok(width - p.side - p.list - p.gap >= 360)
    else assert.equal(p.list, width)
  }
})

test('folds reserve the measured physical gap, including horizontal tabletop mode', () => {
  const spread = panes(794, 724, 382, 9, 0, 0)
  assert.deepEqual(spread, { side: 0, list: 382, gap: 9, split: true, stacked: false })
  const across = panes(1248, 760, 620, 8, 0, 0)
  assert.ok(across.side > 0)
  assert.equal(across.side + across.list + across.gap, 628)
  assert.deepEqual(panes(580, 840, 0, 0, 390, 14),
    { side: 0, list: 390, gap: 14, split: true, stacked: true })
  assert.equal(panes(580, 414, 0, 0, 390, 14).stacked, false)
})

test('search spans text runs and returns the stable block id, folder and highlighted excerpt', () => {
  const [hit] = rows('all', '', false, ' meet AT ')
  assert.equal(targetOf(sample[0], hit, ' meet AT '), 'b')
  assert.ok(hit.summary.includes('Meet at 8:30'))
  assert.deepEqual(marked(hit.summary, 'MEET AT').filter(item => item.match), [
    { text: 'Meet at', match: true }
  ])
  assert.equal(rows('all', '', false, '骑行').length, 1)
  assert.equal(rows('all', '', false, '车灯').length, 1)
  assert.equal(rows('all', '', false, '保养').length, 0)
})

test('task projection retains source identities, excludes blank and deleted tasks, orders incomplete first', () => {
  const tasks = rows('all', '', true)
  assert.deepEqual(tasks.map(t => [t.id, t.target, t.checked]), [
    ['a', 'd', false], ['b', 'f', false], ['a', 'c', true]
  ])
  assert.deepEqual(rows('folder', '骑行', true).map(t => t.target), ['d', 'c'])
  assert.equal(rows('pinned', '', true, '周末').length, 2)
  assert.deepEqual(rows('trash').map(t => t.id), ['c'])
  assert.deepEqual(rows().map(t => t.id), ['a', 'b'])
})

test('default, user and empty folders preserve independent counts and Android colors', () => {
  const result = index.counts()
  assert.deepEqual(result, { all: 2, pinned: 1, trash: 1,
    folders: [{ name: '', count: 1 }, { name: 'Blog', count: 0 }, { name: '骑行', count: 1 }] })
  for (const bad of ['默认', '最近删除', '全部备忘', '已置顶', '未分类', 'bLog', 'A\nB', 'x'.repeat(61)]) {
    assert.ok(folderError(bad, result.folders))
  }
  assert.equal(folderError('本周', result.folders), '')
  assert.equal(tint(''), '#E8B807')
  for (const name of ['Home', '旅行', '骑行🚲']) {
    const sum = Buffer.from(name).reduce((a, b) => a + b)
    assert.equal(tint(name), ['#6459ED', '#3ABFA9', '#59B65A', '#ED6347', '#A954D7', '#E8B807'][sum % 6])
  }
})

test('dialogs use the larger side of a physical fold and recenter when it leaves the window', () => {
  assert.deepEqual(dialogArea(800, 600, 360, 10, 0, 0),
    { width: 430, height: 600, offsetX: 185, offsetY: 0 })
  assert.deepEqual(dialogArea(460, 800, 0, 0, 420, 4),
    { width: 460, height: 420, offsetX: 0, offsetY: -190 })
  assert.deepEqual(dialogArea(340, 550, 360, 10, 0, 0),
    { width: 340, height: 550, offsetX: 0, offsetY: 0 })
})

test('editor and history display the local Chinese date, including midnight', () => {
  assert.equal(dateTime(new Date(2026, 0, 2, 0, 3).getTime()), '2026年1月2日 00:03')
  assert.equal(savedTime(new Date(2026, 0, 2, 0, 3, 5).getTime()), '2026年1月2日 00:03:05')
})

test('a short flick opens or closes the drawer and a slow drag settles at halfway', () => {
  assert.equal(drawerWidth(360, 0), 280.8)
  assert.equal(drawerWidth(720, 0), 410)
  assert.equal(drawerWidth(720, 312), 312)
  assert.equal(drawerTarget(60, 180, 0.2), true)
  assert.equal(drawerTarget(-60, 200, 0.8), false)
  assert.equal(drawerTarget(-60, 610, 0.8), true)
  assert.equal(drawerTarget(60, 420, 0.2), false)
})
