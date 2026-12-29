import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import test from 'node:test'

const fixture = JSON.parse(readFileSync(process.env.JOTFINCH_FIXTURE ??
  new URL('../../../docs/fixtures/rich-note.json', import.meta.url), 'utf8'))
const load = file => readFileSync(new URL('../entry/src/main/ets/' + file + '.ets', import.meta.url), 'utf8')
  .replace(/^import .*$/gm, '')
// Exercise the real ArkTS document transforms. Only the platform bridges are substituted.
const bridges = `
const KeyCode = { KEYCODE_B: 2018, KEYCODE_Z: 2042, KEYCODE_ENTER: 2054, KEYCODE_NUMPAD_ENTER: 2119 }
const KeyType = { Down: 0, Up: 1 }
const util = { generateRandomUUID: () => crypto.randomUUID(),
  TextEncoder: { create: () => ({ encodeInto: s => Buffer.from(s) }) } }
const systemShare = { getSharedData: async want => ({ getRecords: () => want.records }) }
export const packaging = { files: new Map(), saves: 0, cleanup: 0 }
export const picking = { uris: [], options: [], photos: 0 }
export const clipboard = { data: null, fail: false }
export const decoding = { width: 40, height: 30, orientation: '', throwOrientation: false, failTransform: false, calls: [], releasedSources: 0, releasedMaps: 0 }
const fileUri = { getUriFromPath: path => 'file://plus.aimo.jotfinchos' + (path.startsWith('/') ? path : '/' + path) }
const pasteboard = {
  MIMETYPE_TEXT_URI: 'text/uri',
  ShareOption: { INAPP: 0, LOCALDEVICE: 1, CROSSDEVICE: 2 },
  createData: (mimeType, value) => {
    let property = { shareOption: 2, localOnly: false }
    return {
      mimeType, value,
      getProperty: () => ({ ...property }),
      setProperty: next => { property = { ...next } }
    }
  },
  getSystemPasteboard: () => ({
    setData: async data => {
      if (clipboard.fail) throw new Error('pasteboard denied')
      clipboard.data = data
    }
  })
}
const picker = {
  DocumentSelectOptions: class {},
  DocumentViewPicker: class {
    async save() { packaging.saves++; packaging.onPicker?.(); return ['export'] }
    async select(options) { picking.options.push(options); return picking.uris }
  }
}
const photoAccessHelper = {
  PhotoSelectOptions: class {}, PhotoViewMIMETypes: { IMAGE_TYPE: 1 },
  PhotoViewPicker: class { async select(options) { picking.options.push(options); return { photoUris: picking.uris } } }
}
const zlib = { compressFile: async (root, zip) => { packaging.root = root; packaging.output = zip } }
const fs = {
  mkdir: async () => {}, rmdir: async () => { packaging.cleanup++ },
  listFile: async () => [], unlink: async p => { packaging.files.delete(p) },
  copyFile: async (src, dest) => packaging.files.set(dest, src),
  accessSync: path => path === 'original',
  write: async (file, text) => { packaging.files.set(file, text); return packaging.shortWrite ? 1 : Buffer.byteLength(text) },
  open: async uri => ({ fd: uri }), stat: async uri => ({ size: uri.includes('large') ? 11000000 : 32 }),
  read: async (fd, buffer) => { picking.photos++; return fd.includes('partial') ? 1 : buffer.byteLength }, close: async () => {}, OpenMode: { READ_ONLY: 0 }
}
const image = {
  PropertyKey: { ORIENTATION: 'Orientation' },
  createImageSource: input => {
    if (input === 'null-source') return undefined
    const ops = []
    return {
      getImageInfo: async () => ({ size: { width: decoding.width, height: decoding.height }, mimeType: 'image/jpeg' }),
      getImageProperty: async () => {
        if (decoding.throwOrientation) throw new Error('no exif')
        return decoding.orientation
      },
      createPixelMap: async options => {
        const record = { input, options, ops }
        decoding.calls.push(record)
        return {
          ops, options,
          flip: async (h, v) => {
            if (decoding.failTransform) throw new Error('flip failed')
            ops.push(['flip', h, v])
          },
          rotate: async angle => {
            if (decoding.failTransform) throw new Error('rotate failed')
            ops.push(['rotate', angle])
          },
          release: async () => { decoding.releasedMaps++ }
        }
      },
      release: async () => { decoding.releasedSources++ }
    }
  }
}
`
const source = [bridges, load('data/Model'), load('editor/Editing'), load('editor/Transfer')].join('\n')
const core = await import('data:text/javascript;base64,' + Buffer.from(stripTypeScriptTypes(source)).toString('base64'))
const p = (row, col) => ({ row, col })
const defaultStyle = { bold: false, size: 'm' }
const plain = block => core.textOf(block)

test('rich-note fixture retains stable IDs and sizes while formatting a mixed selection', () => {
  const blocks = fixture.blocks
  core.validate(fixture)
  const formatted = core.format(blocks, p(2, 1), p(5, 2), true, '')
  assert.deepEqual(formatted.map(b => b.id), blocks.map(b => b.id))
  assert.equal(formatted[2].runs[0].bold, false)
  assert.equal(formatted[2].runs[1].bold, true)
  assert.equal(formatted[2].runs.at(-1).size, 's')
  assert.deepEqual(formatted.map(plain), blocks.map(plain))
  assert.equal(core.format(formatted, p(2, 0), p(2, 10), false, 'l')[2].runs[1].bold, true)
  assert.equal(blocks[2].runs[0].text, '早上 ')
  assert.equal(blocks[2].runs.length, 3)
})

test('UTF-16 caret positions roundtrip through virtual list markers and image spans', () => {
  const pos = new core.Positions(fixture.blocks)
  assert.equal(pos.ends[0], '沿河骑行 🚲'.length)
  assert.deepEqual(pos.at(pos.starts[5] - 1), p(5, 0))
  for (const [i, block] of fixture.blocks.entries()) {
    for (let c = 0; c <= plain(block).length; c++) assert.deepEqual(pos.at(pos.offset(p(i, c))), p(i, c))
  }
})

test('splitting a styled paragraph carries formatting and retains checklist semantics', () => {
  const original = fixture.blocks
  const style = core.styleAt(original[2], 4)
  const edit = core.replace(original, p(2, 4), p(2, 4), '整\n前', style)
  core.validate({ ...fixture, blocks: edit.blocks })
  assert.equal(edit.blocks[2].id, original[2].id)
  assert.equal(edit.blocks[3].runs[0].bold, true)
  assert.equal(edit.blocks[3].runs[0].size, 'l')
  assert.deepEqual(edit.caret, p(3, 1))
  const check = core.replace(original, p(5, 4), p(5, 4), '\n', defaultStyle)
  assert.equal(check.blocks[5].checked, true)
  assert.equal(check.blocks[6].type, 'check')
  assert.equal(check.blocks[6].checked, false)
  const empty = core.replace(check.blocks, p(6, 0), p(6, 0), '\n', defaultStyle)
  assert.equal(empty.blocks[6].type, 'text')
})

test('cross-paragraph replacements preserve unselected text, unique IDs, images and valid caret', () => {
  const blocks = [core.makeBlock('title', 'AB'), core.makeBlock('text', 'CD'), fixture.blocks[7],
    core.makeBlock('ordered', 'yz'), core.makeBlock('check', '每周')]
  const positions = blocks.flatMap((block, row) => Array.from({ length: plain(block).length + 1 }, (_, col) => p(row, col)))
  for (const [i, a] of positions.entries()) {
    for (const b of positions.slice(i)) {
      for (const input of ['', 'X', '甲\n乙', '\n', 'X\r\nY\n']) {
        const edit = core.replace(blocks, a, b, input, defaultStyle)
        core.validate({ ...fixture, blocks: edit.blocks })
        const text = edit.blocks.map(plain).join('').replace(/\uFFFC/g, '')
        const expected = blocks.slice(0, a.row).map(plain).join('') + plain(blocks[a.row]).slice(0, a.col) +
          input + plain(blocks[b.row]).slice(b.col) + blocks.slice(b.row + 1).map(plain).join('')
        assert.equal(text, expected.replace(/[\r\n\uFFFC]/g, ''))
        const pos = new core.Positions(edit.blocks)
        assert.deepEqual(pos.at(pos.offset(edit.caret)), edit.caret)
        assert.equal(edit.blocks.filter(block => block.type === 'image').length,
          Number(a.row > 2 || (a.row === 2 && a.col === 1) || b.row < 2 || (b.row === 2 && b.col === 0)))
      }
    }
  }
})

test('Markdown preserves rich formatting, escapes syntax and rejects missing originals', () => {
  const paths = new Map([[fixture.blocks[7].attachmentId, 'images/picture-1.png']])
  assert.throws(() => core.markdown(fixture, new Map()), /原图/)
  const md = core.markdown(fixture, paths)
  for (const part of ['# 沿河骑行 🚲', '## 出门前', '<big>**八点半**</big>', '<small> 在桥下集合</small>',
    '- [x] **充好车灯**', '- [ ] 带上备用内胎', '1. 先检查轮胎和 GPS', '![图片](images/picture-1.png)']) {
    assert.ok(md.includes(part), part)
  }
  assert.equal(core.markdown({ blocks: [core.makeBlock('text', '# [x] <tag>&')] }, paths),
    '\\# \\[x\\] &lt;tag\\>&amp;\n')
})

function fakeStore(saved) {
  return {
    space: 'local',
    beginImages() {
      const space = this.space
      const first = saved.length
      const verify = () => { if (space !== this.space) throw Error('账号已变更') }
      return {
        verify,
        stage(bytes, mime) {
          verify()
          saved.push([bytes.byteLength, mime])
          return core.uuid()
        },
        rollback() { saved.splice(first) }
      }
    },
    acceptShare(id, folder, blocks) {
      return id ? { ...fixture, blocks: fixture.blocks.concat(blocks) } : { ...core.makeNote(folder), blocks }
    }
  }
}

test('share validates every URI before adding photos and refuses stale account writes', async () => {
  const good = 'file://media/Photo/123/picture.jpg'
  const docs = 'file://docs/storage/Users/currentUser/Download/second.jpg'
  const records = [{ utd: 'general.hyperlink', content: 'https://example.com/', title: '约骑' },
    { utd: 'general.image', uri: good }, { utd: 'general.jpeg', uri: docs }]
  const draft = await core.readShare({ records })
  assert.deepEqual(draft.uris, [good, docs])
  assert.equal(draft.text, '约骑\nhttps://example.com/')
  for (const uri of ['file:///data/private.jpg', 'file://plus.aimo.jotfinchos/private.jpg', 'file://plus.aimo.JOTFINCHOS/private.jpg', 'file://docs/../secret',
    'https://example.com/pic.jpg']) {
    await assert.rejects(core.readShare({ records: [...records, { utd: 'general.image', uri }] }))
  }
  const saved = []
  const store = fakeStore(saved)
  await assert.rejects(core.appendShare(store, '', '', { ...draft, uris: [good, 'file://docs/large.jpg'] }), /10 MiB/)
  const pending = core.appendShare(store, '', '', draft)
  store.space = 'other'
  await assert.rejects(pending, /账号/)
  assert.deepEqual(saved, [])
  const added = await core.appendShare(store, '', '', draft)
  core.validate(added)
  assert.deepEqual(saved, [[32, 'image/jpeg'], [32, 'image/jpeg']])
  assert.deepEqual(added.blocks.map(b => b.type), ['title', 'text', 'image', 'image', 'text'])
  const appended = await core.appendShare(store, fixture.id, fixture.folder, { text: '追加', uris: [] })
  assert.deepEqual(appended.blocks.slice(0, -1), fixture.blocks)
  assert.equal(plain(appended.blocks.at(-1)), '追加')
})

test('ZIP stages Markdown and a deduplicated original before showing the save picker', async () => {
  const archive = core.packaging
  const context = { cacheDir: 'cache' }
  const store = { space: 'local', imagePath: () => 'absent', sessionValid: () => () => true }
  await assert.rejects(core.exportZip(context, store, [fixture]), /原图/)
  assert.equal(archive.saves, 0)
  assert.equal(archive.cleanup, 1)
  store.imagePath = () => 'original'
  await core.exportZip(context, store, [fixture, fixture])
  const entries = [...archive.files.keys()].filter(path => path.startsWith(archive.root + '/'))
  assert.equal(entries.length, 3)
  assert.equal(archive.files.get(archive.root + '/images/picture-1.jpg'), 'original')
  const notes = entries.filter(file => file.endsWith('.md'))
  assert.equal(notes.length, 2)
  for (const path of notes) assert.ok(archive.files.get(path).includes('![图片](images/picture-1.jpg)'))
  assert.equal(archive.saves, 1)
  assert.equal(archive.files.get('export'), archive.output)
  assert.equal(archive.cleanup, 2)
})

test('hardware shortcuts honor key-down and modifiers, leaving ordinary and AltGr input alone', () => {
  const command = (keyCode, keys = ['ctrl'], type = 0) => core.editorCommand({
    keyCode, type, getModifierKeyState: expected => expected.every(k => keys.includes(k))
  })
  assert.equal(command(2018), 'bold')
  assert.equal(command(2042), 'undo')
  assert.equal(command(2042, ['ctrl', 'shift']), 'redo')
  assert.equal(command(2054), 'check')
  assert.equal(command(2119), 'check')
  assert.equal(command(2042, ['ctrl'], 1), '')
  assert.equal(command(2018, ['ctrl', 'alt']), '')
  assert.equal(command(2054, []), '')
  assert.equal(command(2019), '')
  assert.equal(core.editorCommand({ keyCode: 2042, type: 0 }), '')
})

test('ZIP reads one ID at a time and preserves Unicode letters without directory separators', async () => {
  const archive = core.packaging
  const context = { cacheDir: 'cache' }
  const n = core.makeNote()
  n.blocks = [core.makeBlock('title', 'Café/Дневник 旅の記録 ٣')]
  const seen = []
  const store = { space: 'local', note: id => { seen.push(id); return { ...n, id } }, sessionValid: () => () => true }
  await core.exportZip(context, store, ['a', 'b'])
  assert.deepEqual(seen, ['a', 'b'])
  assert.ok(archive.files.has(archive.root + '/001-Café_Дневник 旅の記録 ٣.md'))
  n.deleted = true
  const saved = archive.saves
  await assert.rejects(core.exportZip(context, store, ['a']), /已更改/)
  assert.equal(archive.saves, saved)
})

test('both pickers handle more than nine images in order, cancellation and later failures roll back all staged files', async () => {
  const uris = Array.from({ length: 13 }, (_, i) => 'file://docs/Pictures/' + i + '.jpeg')
  const saved = [], store = fakeStore(saved)
  const draft = await core.readShare({ records: uris.map(uri => ({ utd: 'general.image', uri })) })
  const valid = () => true
  core.picking.uris = uris
  for (const files of [true, false]) {
    const start = core.picking.photos
    let inserted
    await core.pickPhotos({}, store, files, valid, pics => { inserted = pics }, n => {
      assert.equal(core.picking.photos - start, n)
      assert.equal(saved.length, n)
    })
    assert.equal(inserted.length, 13)
    assert.equal(new Set(inserted.map(block => block.attachmentId)).size, 13)
    assert.equal(core.picking.options.at(-1).maxSelectNumber, 500)
    if (files) assert.deepEqual(core.picking.options.at(-1).fileSuffixFilters, ['图片|.jpg,.jpeg,.png,.webp'])
    else assert.equal(core.picking.options.at(-1).MIMEType, 1)
    saved.length = 0
  }
  await assert.rejects(core.pickPhotos({}, store, true, valid, () => { throw Error('database full') }), /database full/)
  assert.deepEqual(saved, [])
  core.picking.uris = []
  await core.pickPhotos({}, store, true, valid, () => assert.fail('cancelled picker should not insert'))
  await assert.rejects(core.appendShare(store, '', '', { text: '', uris: uris.concat('file://docs/partial.jpg') }), /不完整/)
  assert.deepEqual(saved, [])
  await assert.rejects(core.appendShare(store, '', '', draft, () => saved.length < 6), /取消/)
  assert.deepEqual(saved, [])
  await assert.rejects(core.appendShare(store, '', '', draft, valid, count => {
    if (count === 8) store.space = 'bob'
  }), /账号/)
  assert.deepEqual(saved, [])
  store.acceptShare = () => { throw Error('disk full') }
  await assert.rejects(core.appendShare(store, '', '', draft), /disk full/)
  assert.deepEqual(saved, [])
})

test('an expired picker session cannot export a note or an image from the previous account', async () => {
  const context = { cacheDir: 'cache' }
  const store = { sessionValid: () => () => active }
  const archive = core.packaging
  let active = true
  archive.files.delete('export')
  archive.onPicker = () => { active = false }
  try {
    await assert.rejects(core.exportZip(context, store, [core.makeNote()]), /账号/)
    assert.ok(!archive.files.has('export'))
    active = true
    await assert.rejects(core.savePhoto(context, 'original', () => active), /账号/)
    assert.ok(!archive.files.has('export'))
    await assert.rejects(core.copyPhoto(context, 'original', () => active), /账号/)
  } finally {
    archive.onPicker = undefined
  }
  active = true
  const before = archive.saves
  archive.shortWrite = true
  try {
    const n = core.makeNote()
    n.blocks = [core.makeBlock('text', '写入测试')]
    await assert.rejects(core.exportZip(context, store, [n]), /不完整/)
    assert.equal(archive.saves, before)
  } finally { archive.shortWrite = false }
})

test('all eight editing tools fit split windows from 272 vp, with horizontal scrolling below that', () => {
  for (const width of [272, 280, 292, 315.5, 320, 360, 440, 810]) {
    const button = core.toolWidth(width)
    assert.ok(button >= 34 && button <= 48)
    assert.ok(button * 8 <= width)
  }
  assert.equal(core.toolWidth(280), 35)
  assert.equal(core.toolWidth(250), 34)
})

test('search highlight segments cap note-wide hits at 250 and count cross-run matches once', () => {
  assert.equal(core.MAX_HIGHLIGHTS, 250)
  const cross = [
    { text: 'He', bold: false, size: 'm' },
    { text: 'llo hElLo hello', bold: true, size: 'l' }
  ]
  const res = core.highlightSegments(cross, 'hello', 2)
  assert.equal(res.remaining, 0)
  assert.equal(res.segments.map(s => s.text).join(''), 'Hello hElLo hello')
  const highlighted = res.segments.filter(s => s.highlight).map(s => s.text)
  assert.deepEqual(highlighted, ['He', 'llo', 'hElLo'])

  let remaining = core.MAX_HIGHLIGHTS
  let hits = 0
  const many = Array.from({ length: 10 }, () => [{ text: 'a '.repeat(40), bold: false, size: 'm' }])
  for (const runs of many) {
    const out = core.highlightSegments(runs, 'a', remaining)
    remaining = out.remaining
    hits += out.segments.filter(s => s.highlight).length
    assert.equal(out.segments.map(s => s.text).join(''), runs[0].text)
  }
  assert.equal(hits, 250)
  assert.equal(remaining, 0)
})

test('preview decoding downsamples preserving aspect ratio, applies EXIF orientation and releases on error', async () => {
  assert.deepEqual(core.downsampleSize(4000, 3000, 768), { width: 768, height: 576 })
  assert.deepEqual(core.downsampleSize(600, 400, 768), { width: 600, height: 400 })
  assert.deepEqual(core.downsampleSize(8000, 2000, 2048), { width: 2048, height: 512 })
  assert.deepEqual(core.exifTransform('Top-left'), { flipH: false, flipV: false, rotate: 0 })
  assert.deepEqual(core.exifTransform('Top-right'), { flipH: true, flipV: false, rotate: 0 })
  assert.deepEqual(core.exifTransform('Bottom-right'), { flipH: false, flipV: false, rotate: 180 })
  assert.deepEqual(core.exifTransform('Bottom-left'), { flipH: false, flipV: true, rotate: 0 })
  assert.deepEqual(core.exifTransform('Left-top'), { flipH: true, flipV: false, rotate: 270 })
  assert.deepEqual(core.exifTransform('Right-top'), { flipH: false, flipV: false, rotate: 90 })
  assert.deepEqual(core.exifTransform('Right-bottom'), { flipH: true, flipV: false, rotate: 90 })
  assert.deepEqual(core.exifTransform('Left-bottom'), { flipH: false, flipV: false, rotate: 270 })

  const d = core.decoding
  const prevSources = d.releasedSources
  const prevMaps = d.releasedMaps
  try {
    d.width = 4032
    d.height = 3024
    d.orientation = 'Right-top'
    d.throwOrientation = false
    d.failTransform = false
    const rotated = await core.decodePreview('/sandbox/photo.jpg', 768)
    assert.deepEqual(rotated.options, { desiredSize: { width: 768, height: 576 }, editable: true })
    assert.deepEqual(rotated.ops, [['rotate', 90]])
    assert.equal(d.releasedSources, prevSources + 1)

    d.orientation = ''
    d.throwOrientation = true
    const plainImg = await core.decodePreview('/sandbox/photo.png', 768)
    assert.deepEqual(plainImg.options, { desiredSize: { width: 768, height: 576 }, editable: false })
    assert.deepEqual(plainImg.ops, [])
    assert.equal(d.releasedSources, prevSources + 2)

    d.throwOrientation = false
    d.orientation = 'Left-top'
    d.failTransform = true
    await assert.rejects(core.decodePreview('/sandbox/bad.jpg', 768), /flip failed/)
    assert.equal(d.releasedMaps, prevMaps + 1)
    assert.equal(d.releasedSources, prevSources + 3)
  } finally {
    d.width = 40
    d.height = 30
    d.orientation = ''
    d.throwOrientation = false
    d.failTransform = false
  }
})

test('copyPhoto writes clipboard URI with ShareOption.LOCALDEVICE so local cross-app paste works', async () => {
  core.clipboard.data = null
  core.clipboard.fail = false
  await core.copyPhoto({ cacheDir: 'cache' }, 'original', () => true)
  assert.ok(core.clipboard.data)
  assert.equal(core.clipboard.data.mimeType, 'text/uri')
  assert.equal(core.clipboard.data.getProperty().shareOption, 1)
})

test('runtime bundleName protects test builds from self-sandbox share and picker URIs', async () => {
  const testBundle = 'plus.aimo.jotfinchos.test'
  const selfUri = 'file://plus.aimo.jotfinchos.test/data/storage/el2/base/files/secret.jpg'
  const selfUpper = 'file://PLUS.AIMO.JOTFINCHOS.TEST/data/secret.jpg'
  await assert.rejects(core.readShare({ records: [{ utd: 'general.image', uri: selfUri }] }, testBundle), /无效/)
  await assert.rejects(core.readShare({ records: [{ utd: 'general.image', uri: selfUpper }] }, testBundle), /无效/)
  const saved = []
  const store = fakeStore(saved)
  await assert.rejects(core.appendShare(store, '', '', { text: '', uris: [selfUri] }, () => true, () => {}, testBundle), /无效/)
  core.picking.uris = [selfUri]
  await assert.rejects(core.pickPhotos({ applicationInfo: { name: testBundle } }, store, true, () => true, () => {}), /无效/)
  assert.deepEqual(saved, [])
})

test('incremental offsets match rebuilding positions for inline edits and list prefixes', () => {
  const blocks = ['text', 'check', 'ordered', 'bullet', 'text'].map(type => core.makeBlock(type, '文字'))
  const pos = new core.Positions(blocks)
  for (const [row, text] of [[1, '🎉文字'], [4, '末尾输入'], [0, '删'], [2, '']]) {
    const run = blocks[row].runs[0]
    pos.shift(row, text.length - run.text.length)
    run.text = text
    const fresh = new core.Positions(blocks)
    assert.deepEqual(pos, fresh)
    for (let i = 0; i <= pos.ends.at(-1); i++) {
      const expected = pos.ends.findIndex(end => end >= i)
      assert.equal(pos.at(i).row, expected)
    }
  }
})

test('image windows are bounded at the top, middle and end of long photo notes', () => {
  const rows = Array.from({ length: 500 }, (_, i) => 3 * i)
  assert.deepEqual(core.imageWindow(rows, 0, 12), rows.slice(0, 12))
  assert.deepEqual(core.imageWindow(rows, 303, 12), rows.slice(99, 111))
  assert.deepEqual(core.imageWindow(rows, 5000, 12), rows.slice(-12))
  assert.deepEqual(core.imageWindow([1, 4], 100, 12), [1, 4])
})
