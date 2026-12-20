import { test } from 'node:test'
import assert from 'node:assert/strict'
import { toDoc, fromDoc } from '../src/editor'
import { accept, freeze, line, lines, newNote, ready, uuid, type Row } from '../src/model'

test('native JSON survives a rich-text round trip with Unicode, sizes and images', () => {
  const blocks = [
    line('title', '周末购物清单'),
    { ...line('check', '鸡蛋'), checked: true },
    {
      ...line('check'),
      runs: [
        { text: '牛奶 🥛', bold: true, size: 'l' as const },
        { text: '全脂', bold: false, size: 's' as const },
      ],
    },
    { ...line('image'), attachmentId: uuid() },
    line('ordered', '咖啡'),
    line('text'),
  ]
  const result = fromDoc(toDoc(blocks))
  assert.deepEqual(result, blocks)
  assert.deepEqual(lines({ ...newNote(), blocks: result }), [
    '周末购物清单',
    '鸡蛋',
    '牛奶 🥛全脂',
    '图片',
    '咖啡',
  ])
})

test('offline retries retain the exact frozen operation while new input stays dirty', () => {
  const note = newNote()
  note.blocks[0] = line('title', '购物')
  const pending = freeze({ note, dirty: true })
  const row: Row = { note: { ...note, folder: '家庭' }, pending, dirty: true }
  assert.deepEqual(freeze(JSON.parse(JSON.stringify(row))), pending)
  const [result] = accept(row, { ...note, rev: 1, pinned: true }, false)
  assert.equal(result.note.folder, '家庭')
  assert.equal(result.note.pinned, true)
  assert.ok(result.dirty)
  assert.equal(result.base?.rev, 1)
  assert.notEqual(freeze(result).opId, pending.opId)
})

test('conflicting versions preserve the remote original and queue an independent copy', () => {
  const prior = { ...newNote(), rev: 1 }
  const saved = { ...prior, blocks: [line('title', '会议安排')], rev: 2 }
  const local = { ...prior, blocks: [line('title', '明天开会')] }
  const row = { note: local, base: prior, dirty: true }
  const [original, copy] = accept({ ...row, pending: freeze(row) }, saved, true)
  assert.deepEqual(original, ready(saved))
  assert.ok(copy.dirty)
  assert.notEqual(original.note.id, copy.note.id)
  assert.equal(copy.note.rev, 0)
  assert.deepEqual(lines(copy.note), ['冲突副本 · 明天开会', '明天开会'])
})

test('overlapping edits after a frozen save are never silently lost', () => {
  const note = { ...newNote(), blocks: [line('text', 'a')] }
  const row = { note, dirty: true }
  const rows = accept(
    { ...row, pending: freeze(row), note: { ...note, blocks: [line('text', 'local')] } },
    { ...note, rev: 1, blocks: [line('text', 'remote')] },
    false,
  )
  assert.equal(rows.length, 2)
  assert.deepEqual(lines(rows[0].note), ['remote'])
  assert.equal(lines(rows[1].note).at(-1), 'local')
})
