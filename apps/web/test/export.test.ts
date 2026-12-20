import assert from 'node:assert/strict'
import { test } from 'node:test'
import { exportNotes } from '../src/markdown'
import { newNote, line, uuid } from '../src/model'

test('Markdown preserves checklists, list numbering, spaces, sizes and bold text', async () => {
  const note = {
    ...newNote(),
    blocks: [
      line('title', '../骑行/路线'),
      { ...line('check', '补水'), checked: true },
      {
        ...line('check'),
        runs: [
          { text: ' 牛奶 ', bold: true, size: 'l' as const },
          { text: '半升', bold: false, size: 's' as const },
        ],
      },
      line('ordered', '第一站'),
      line('ordered', '第二站'),
      line('text', '[链接](javascript:test)'),
    ],
  }
  const { name, body } = await exportNotes([note], async () => {
    throw Error()
  })
  assert.equal(name, '-骑行-路线.md')
  const md = await body.text()
  assert.ok(md.includes('- [x] 补水\n- [ ] <big> **牛奶** </big><small>半升</small>'))
  assert.ok(md.includes('1. 第一站\n2. 第二站'))
  assert.ok(md.includes('\\[链接\\]'))
})

test('original bytes remain untouched, repeated images use one relative path, unsafe or missing parts reject export', async () => {
  const id = uuid()
  const note = {
    ...newNote(),
    blocks: [
      line('title', '图片笔记'),
      { ...line('image'), attachmentId: id },
      { ...line('image'), attachmentId: id },
    ],
  }
  const png = Buffer.from(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=',
    'base64',
  )
  let reads = 0
  const result = await exportNotes([note], async () => {
    reads++
    return new Blob([png], { type: 'image/jpeg' })
  })
  assert.equal(reads, 1)
  assert.equal(result.name, '图片笔记.zip')
  const bytes = Buffer.from(await result.body.arrayBuffer())
  assert.equal(bytes.readUInt32LE(0), 0x04034b50)
  assert.ok(bytes.includes(png))
  assert.ok(bytes.includes('![图片](images/' + id + '.png)'))
  assert.equal(bytes.readUInt16LE(bytes.length - 12), 2)
  await assert.rejects(
    exportNotes([note], async () => {
      throw Error()
    }),
    /原图/,
  )
  const malicious = { ...note, blocks: [{ ...line('image'), attachmentId: '../../outside' }] }
  await assert.rejects(
    exportNotes([malicious], async () => {
      throw Error()
    }),
    /标识/,
  )
})
