import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { randomUUID } from 'node:crypto'
import { note, resolve } from '../src/model.js'

const sample = JSON.parse(readFileSync(new URL('../../../docs/fixtures/rich-note.json', import.meta.url), 'utf8'))

test('shared rich-text fixture preserves every field through validation and concurrent edits', () => {
  const base = note.parse(sample)
  assert.deepEqual(base, sample)
  const local = structuredClone(base)
  const remote = structuredClone(base)
  const expected = structuredClone(base)
  for (const n of [local, expected]) n.blocks.find((b) => b.type === 'check' && !b.checked)!.checked = true
  for (const n of [remote, expected]) n.blocks.find((b) => b.type === 'heading')!.runs[0]!.bold = true
  remote.rev++
  const result = resolve({ opId: randomUUID(), base, note: local }, remote)
  assert.equal(result.error, undefined)
  assert.deepEqual(result.note, { ...expected, rev: remote.rev + 1, updatedAt: result.note.updatedAt })
})
