import { test } from 'node:test'
import assert from 'node:assert/strict'
import { EditorState, NodeSelection, TextSelection } from 'prosemirror-state'
import { fromDoc, insertPictures, toDoc } from '../src/editor'
import { line, text, uuid, type Block } from '../src/model'
import { matches, snippet } from '../src/search'

test('dropping files at any boundary never replaces the existing picture or unrelated selection', () => {
  const previous = uuid(),
    first = uuid(),
    second = uuid()
  const initial = { ...line('image'), attachmentId: previous }
  for (const blocks of [
    [initial],
    [line('title'), initial, line('text')],
    [line('title', '出行'), initial, line('text', '路线')],
    [initial, { ...line('image'), attachmentId: uuid() }],
  ]) {
    const doc = toDoc(blocks)
    const oldImages = blocks.flatMap((b) => (b.attachmentId ? [b.attachmentId] : []))
    const offset = blocks[0].type === 'image' ? 0 : doc.firstChild!.nodeSize
    const state = EditorState.create({ doc, selection: NodeSelection.create(doc, offset) })
    for (let pos = 0; pos <= doc.content.size; pos++) {
      const next = fromDoc(insertPictures(state, [first, second], pos).doc)
      const images = next.flatMap((b) => (b.attachmentId ? [b.attachmentId] : []))
      assert.equal(images.length, oldImages.length + 2)
      assert.equal(images[images.indexOf(first) + 1], second)
      assert.deepEqual(
        images.filter((id) => id !== first && id !== second),
        oldImages,
      )
      assert.equal(next.map(text).join(''), blocks.map(text).join(''))
    }
  }
})

test('only explicit paste replaces the selected text', () => {
  const doc = toDoc([line('text', '旧稿 场地 新稿')])
  const state = EditorState.create({ doc, selection: TextSelection.create(doc, 4, 6) })
  assert.equal(insertPictures(state, [uuid()], 1).doc.textContent, '旧稿 场地 新稿')
  assert.equal(insertPictures(state, [uuid()]).doc.textContent, '旧稿  新稿')
})

test('literal search crosses font and bold boundaries, with snippets inside long paragraphs', () => {
  const blocks: Block[] = [
    line('title', '读书笔记'),
    line('text', '下周计划'),
    {
      ...line('text'),
      runs: [
        { text: '旅行 🚲 '.repeat(100) + 'A.+[', bold: true, size: 'm' },
        { text: 'B]。' + '风景。'.repeat(100), bold: false, size: 's' },
      ],
    },
  ]
  const doc = toDoc(blocks)
  const query = 'a.+[b]'
  const [found] = matches(doc, query).find()
  assert.equal(doc.textBetween(found.from, found.to), 'A.+[B]')
  assert.deepEqual(fromDoc(doc), blocks)
  const summary = snippet(blocks.map(text), query)
  assert.ok(summary.includes('A.+[B]'))
  assert.ok(summary.startsWith('…') && summary.length < 100)
})
