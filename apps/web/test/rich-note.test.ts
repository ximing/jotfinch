import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { fromDoc, toDoc } from '../src/editor'
import type { Note } from '../src/model'

test('shared rich-text fixture survives a complete editor round trip', () => {
  const path = new URL('../../../docs/fixtures/rich-note.json', import.meta.url)
  const sample: Note = JSON.parse(readFileSync(path, 'utf8'))
  const blocks = fromDoc(toDoc(structuredClone(sample.blocks)))
  assert.deepEqual(blocks, sample.blocks)
})
