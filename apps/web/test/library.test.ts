import { test } from 'node:test'
import assert from 'node:assert/strict'
import { folderTint, library, toggleTask } from '../src/library'
import { newNote, line } from '../src/model'
import { snippet } from '../src/search'

test('counts stay global when filtering, including the default and empty folders', () => {
  const recent = { ...newNote(), updatedAt: 4 }
  const pin = { ...newNote('旅行'), pinned: true, updatedAt: 1 }
  const trash = { ...pin, id: 'deleted', deleted: true }
  const inScope = (scope: string) => library([recent, trash, pin], ['空'], scope, '', false)
  const all = inScope('all')
  assert.deepEqual([all.live, all.trash, all.pinned], [2, 1, 1])
  assert.deepEqual([...all.counts], [['', 1], ['空', 0], ['旅行', 1]])
  assert.deepEqual(all.rows.map(r => r.note), [pin, recent])
  for (const [scope, note] of [['pinned', pin], ['f:旅行', pin], ['f:', recent], ['trash', trash]] as const) {
    assert.deepEqual(inScope(scope).rows, [{ note }])
    assert.deepEqual(inScope(scope).counts, all.counts)
  }
})

test('tasks are projections of nonempty checklist lines, searchable by title, folder and item', () => {
  const note = newNote('工作')
  const done = { ...line('check', '预订车票'), checked: true }
  const todo = line('check', '整理 PDF')
  note.blocks = [line('title', '周一'), done, line('check', '  '), todo, line('text', '另有安排')]
  const result = (q: string) => library([note, { ...note, deleted: true }], [], 'all', q, true)
  assert.equal(result('').remaining, 1)
  for (const term of ['', '周一', '工作']) assert.deepEqual(result(term).rows.map(r => r.task), [todo, done])
  assert.deepEqual(result(' pdf ').rows, [{ note, task: todo, label: '整理 PDF' }])
  assert.equal(result('车票').remaining, 0)
  assert.equal(result('另有').rows.length, 0)
  assert.equal(library([note], [], 'all', '另有', false).rows.length, 1)
})

test('a delayed task click respects deletion, moves, repeated clicks and edits on another device', () => {
  const item = line('check', '带伞')
  const note = { ...newNote('旅行'), blocks: [line('text', '出发'), item] }
  const changed = toggleTask(note, item.id, true)!
  assert.deepEqual(changed, { ...note, blocks: [note.blocks[0], { ...item, checked: true }] })
  assert.equal(item.checked, false)
  assert.equal(toggleTask(changed, item.id, true), undefined)
  assert.equal(toggleTask(note, 'removed', true), undefined)
  assert.equal(toggleTask(note, note.blocks[0].id, true), undefined)
  assert.equal(toggleTask({ ...note, deleted: true }, item.id, true), undefined)
})

test('folder colors use UTF-8 bytes and search snippets preserve supplementary characters', () => {
  assert.equal(folderTint(''), '#e8b807')
  assert.equal(folderTint('旅行'), '#ed6347')
  assert.equal(folderTint('旅行🕊️'), '#3abfa9')
  const prefix = '🐦'.repeat(6)
  assert.equal(snippet(['其他'.repeat(10000) + prefix + '旅程'], '旅'), '…' + prefix + '旅程')
})
