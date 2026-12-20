import { test } from 'node:test'
import assert from 'node:assert/strict'
import type { Store } from '../src/db'
import { newNote, line, lines, type Request, type Row } from '../src/model'
import { Workspace } from '../src/sync'

// Each test file has a separate Node process. Drive the actual sync loop,
// with browser timers paused so each pass represents one wake-up.
Object.defineProperty(globalThis, 'localStorage', { value: { getItem: () => 'on' } })
Object.defineProperty(globalThis, 'navigator', { value: { onLine: true } })
Object.defineProperty(globalThis, 'window', { value: { setTimeout: () => 0 } })

for (const status of [400, 413, 422]) {
  test('HTTP ' + status + ' frees the frozen operation and keeps unrelated notes moving', async (t) => {
    const note = { ...newNote(), blocks: [line('title', '待修改')] }
    const other = { ...newNote(), blocks: [line('title', '其他笔记')] }
    const stored = new Map<string, Row>()
    const db = {
      save: async (rows: Row[]) => {
        for (const row of rows) stored.set(row.note.id, structuredClone(row))
      },
      initial: async () => ({ rows: [...stored.values()], cursor: 0 }),
      uploads: async () => [],
    } as unknown as Store
    const sent: Request[] = []
    let ws = new Workspace(db, () => {}, 'account-test')
    t.mock.method(globalThis, 'fetch', async (url: string, init: RequestInit) => {
      if (url === '/api/changes?since=0') return Response.json({ cursor: 0, notes: [], more: false })
      const op: Request = JSON.parse(String(init.body))
      sent.push(op)
      if (sent.length === 1) {
        // 400 arrives after subsequent input. 413/422 are fixed after restart.
        if (status === 400) ws.edit({ ...note, blocks: [line('title', '已缩短')] })
        return Response.json({ error: 'invalid_request' }, { status })
      }
      return Response.json({ note: { ...op.note, rev: 1 } })
    })
    ws.edit(note)
    ws.edit(other)
    await ws['sync']()
    assert.equal(stored.get(note.id)?.pending, undefined)
    assert.ok(stored.get(note.id)?.dirty)
    assert.equal(stored.get(other.id)?.dirty, false)
    ws = new Workspace(db, () => {}, 'account-test')
    await ws.load()
    if (status !== 400) {
      await ws['sync']()
      assert.equal(sent.length, 2, 'unchanged rejection must not loop')
      ws.edit({ ...note, blocks: [line('title', '已缩短')] })
    }
    await ws['sync']()
    assert.equal(sent.length, 3)
    assert.notEqual(sent[2].opId, sent[0].opId)
    assert.deepEqual(lines(sent[2].note), ['已缩短'])
    assert.equal(stored.get(note.id)?.dirty, false)
  })
}

test('lost acknowledgements keep the exact pending operation', async (t) => {
  const note = { ...newNote(), blocks: [line('title', '仍待确认')] }
  const sent: Request[] = []
  const db = { save: async () => {}, uploads: async () => [] } as unknown as Store
  const ws = new Workspace(db, () => {}, 'account-test')
  t.mock.method(globalThis, 'fetch', async (_url: string, init: RequestInit) => {
    sent.push(JSON.parse(String(init.body)))
    return Response.json({ error: 'gateway' }, { status: 502 })
  })
  ws.edit(note)
  await ws['sync']()
  ws.edit({ ...note, blocks: [line('title', '更新的内容')] })
  await ws['sync']()
  assert.deepEqual(sent[0], sent[1])
  assert.deepEqual(lines(ws.notes.get(note.id)!.note), ['更新的内容'])
})
