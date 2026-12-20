import { test } from 'node:test'
import assert from 'node:assert/strict'
import type { Store, StoredImage } from '../src/db'
import { Versions, type Snapshot } from '../src/history'
import { line, newNote, type Row, uuid, freeze } from '../src/model'
import { Workspace } from '../src/sync'

test('capture one version per minute, plus new editing sessions, removed images and major changes', () => {
  const edits = new Versions()
  const n = newNote()
  const at = (s: string) => ({
    ...n,
    blocks: [{ ...n.blocks[0], runs: [{ text: s, size: 'm' as const, bold: false }] }],
  })
  const a = at('水'),
    b = at('水壶'),
    c = at('水壶和背包都在车上。'),
    d = at('水壶和背包都在车上。明天 9 时见。')
  assert.equal(edits.capture(undefined, a, false, 1000), undefined)
  assert.equal(edits.capture(a, b, false, 1001)?.note, a)
  assert.equal(edits.capture(b, c, false, 61000), undefined)
  assert.equal(edits.capture(c, d, false, 61001)?.note, c)
  assert.equal(edits.capture(d, at('紧急改期。'), false, 61002)?.note, d)
  const withPhoto = { ...d, blocks: [...d.blocks, { ...line('image'), attachmentId: uuid() }] }
  assert.equal(edits.capture(d, withPhoto, false, 61003), undefined)
  assert.equal(edits.capture(withPhoto, d, false, 61004)?.note, withPhoto)
  assert.equal(edits.capture(c, d, false, 61005), undefined)
  edits.leave(d.id)
  assert.equal(edits.capture(c, d, false, 61006)?.note, c)
  assert.equal(edits.capture(d, { ...d, rev: 77, updatedAt: 9999 }, false, 61007), undefined)
})

test('revision-only acknowledgements do not capture versions even when key order differs', () => {
  const edits = new Versions()
  const note = { ...newNote(), blocks: [line('text', '内容'), { ...line('image'), attachmentId: uuid() }] }
  const blocks = note.blocks.map(({ id, type, runs, checked, attachmentId }) => ({
    id,
    runs,
    attachmentId,
    checked,
    type,
  }))
  assert.equal(edits.capture(note, { ...note, blocks, rev: 23 }), undefined)
})

test('batch and restore keep the frozen operation and save originals, versions and rows in one call', async () => {
  const saves: { rows: Row[]; versions: Snapshot[]; images: StoredImage[] }[] = []
  const db = {
    save: async (rows: Row[], _: number | undefined, versions: Snapshot[], images: StoredImage[]) => {
      saves.push({ rows, versions, images })
    },
  } as unknown as Store
  const ws = new Workspace(db, () => {})
  const n = { ...newNote(), rev: 8, blocks: [line('text', '骑行')] }
  const image = { id: uuid(), body: new Blob(['file']) }
  const newPhoto = { ...n, blocks: [...n.blocks, { ...line('image'), attachmentId: image.id }] }
  ws.edit(newPhoto, true, [image])
  assert.deepEqual(saves[0].images, [image])
  assert.equal(saves[0].rows[0].note.blocks.at(-1)?.attachmentId, image.id)
  const current = ws.notes.get(n.id)!
  const pending = freeze(current)
  ws.notes.set(n.id, { ...current, pending })
  const deleted = { ...newNote(), deleted: true }
  ws.notes.set(deleted.id, { note: deleted, dirty: false })
  assert.equal(await ws.move([n.id, deleted.id, n.id], '旅行'), 1)
  assert.equal(saves[1].versions[0].note.folder, '')
  assert.equal(saves[1].rows[0].pending, pending)
  assert.equal(ws.notes.get(deleted.id)?.note.folder, '')
  const restored = await ws.restore({ note: { ...n, rev: 1, deleted: true }, at: 123 })
  assert.equal(restored?.rev, 8)
  assert.equal(restored?.deleted, false)
  assert.equal(saves[2].versions[0].note.folder, '旅行')
  assert.equal(saves[2].versions[0].note.blocks.at(-1)?.attachmentId, image.id)
  assert.equal(saves[2].rows[0].pending, pending)
  assert.equal(saves[2].rows[0].dirty, true)
})
