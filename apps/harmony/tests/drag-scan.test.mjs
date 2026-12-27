import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import test from 'node:test'

const load = file => readFileSync(new URL('../entry/src/main/ets/' + file + '.ets', import.meta.url), 'utf8')
  .replace(/^import .*$/gm, '')

const bridges = `
const KeyCode = { KEYCODE_B: 2018, KEYCODE_Z: 2042, KEYCODE_ENTER: 2054, KEYCODE_NUMPAD_ENTER: 2119 }
const KeyType = { Down: 0, Up: 1 }
const util = {
  generateRandomUUID: () => crypto.randomUUID(),
  TextEncoder: { create: () => ({ encodeInto: s => Buffer.from(s) }) }
}
const systemShare = { getSharedData: async want => ({ getRecords: () => want.records }) }
const fileUri = {
  getUriFromPath: path => 'file://plus.aimo.jotfinchos' + (path.startsWith('/') ? path : '/' + path)
}
const pasteboard = {
  MIMETYPE_TEXT_URI: 'text/uri',
  ShareOption: { INAPP: 0, LOCALDEVICE: 1, CROSSDEVICE: 2 },
  createData: () => ({ getProperty: () => ({}), setProperty: () => {} }),
  getSystemPasteboard: () => ({ setData: async () => {} })
}
const picker = {
  DocumentSelectOptions: class {},
  DocumentViewPicker: class { async save() { return [] } async select() { return [] } }
}
const photoAccessHelper = {
  PhotoSelectOptions: class {}, PhotoViewMIMETypes: { IMAGE_TYPE: 1 },
  PhotoViewPicker: class { async select() { return { photoUris: [] } } }
}
const zlib = { compressFile: async () => {} }

export const mockIo = { mime: 'image/jpeg', width: 800, height: 600, failDecode: false }
const fs = {
  mkdir: async () => {}, rmdir: async () => {}, listFile: async () => [],
  unlink: async () => {}, copyFile: async () => {}, accessSync: () => true,
  write: async (_fd, text) => Buffer.byteLength(text),
  open: async uri => ({ fd: uri }),
  stat: async uri => ({ size: uri.includes('large') ? 11 * 1024 * 1024 : 64 }),
  read: async (fd, buffer) => fd.includes('partial') ? 1 : buffer.byteLength,
  close: async () => {},
  OpenMode: { READ_ONLY: 0 }
}
const image = {
  PropertyKey: { ORIENTATION: 'Orientation' },
  createImageSource: () => ({
    getImageInfo: async () => ({
      size: { width: mockIo.width, height: mockIo.height },
      mimeType: mockIo.mime
    }),
    createPixelMap: async () => {
      if (mockIo.failDecode) throw new Error('corrupt stream')
      return { release: async () => {} }
    },
    release: async () => {}
  })
}

const uniformTypeDescriptor = {
  UniformDataType: {
    TEXT: 'general.text',
    PLAIN_TEXT: 'general.plain-text',
    HTML: 'general.html',
    HYPERLINK: 'general.hyperlink',
    IMAGE: 'general.image',
    FILE: 'general.file',
    FILE_URI: 'general.file-uri',
    VIDEO: 'general.video',
    AUDIO: 'general.audio',
    DIRECTORY: 'general.directory',
    FOLDER: 'general.folder'
  },
  getTypeDescriptor: typeId => ({
    belongsTo: target => {
      if (typeId === target) return true
      if (target === 'general.image') {
        return ['general.jpeg', 'general.png', 'general.webp', 'general.heic'].includes(typeId)
      }
      if (target === 'general.video') return typeId === 'general.mpeg-4'
      if (target === 'general.audio') return typeId === 'general.mp3'
      if (target === 'general.directory') return typeId === 'general.folder'
      return false
    }
  })
}

class MockUnifiedRecord {
  constructor(type = '') { this._type = type; this._entries = new Map() }
  getType() { return this._type }
  getTypes() { return [this._type, ...this._entries.keys()].filter(Boolean) }
  addEntry(type, value) { this._entries.set(type, value) }
  getEntry(type) { return this._entries.get(type) }
  getValue() { return undefined }
}
class MockPlainText extends MockUnifiedRecord {
  constructor() { super('general.plain-text'); this.textContent = '' }
}
class MockHyperlink extends MockUnifiedRecord {
  constructor() { super('general.hyperlink'); this.url = ''; this.description = '' }
}
class MockImage extends MockUnifiedRecord {
  constructor() { super('general.image'); this.imageUri = ''; this.uri = '' }
}
class MockFile extends MockUnifiedRecord {
  constructor() { super('general.file'); this.uri = '' }
}
class MockUnifiedData {
  constructor(record) { this._records = record ? [record] : [] }
  addRecord(record) { this._records.push(record) }
  getRecords() { return this._records }
}
const unifiedDataChannel = {
  UnifiedRecord: MockUnifiedRecord,
  PlainText: MockPlainText,
  Hyperlink: MockHyperlink,
  Image: MockImage,
  File: MockFile,
  UnifiedData: MockUnifiedData,
  ProgressIndicator: { NONE: 0, DEFAULT: 1 },
  ListenerStatus: {
    FINISHED: 0, PROCESSING: 1, CANCELED: 2,
    INNER_ERROR: 200, INVALID_PARAMETERS: 201, DATA_NOT_FOUND: 202, SYNC_FAILED: 203, COPY_FILE_FAILED: 204
  }
}
`

const source = [
  bridges,
  load('data/Model'),
  load('editor/Editing'),
  load('editor/Transfer'),
  load('editor/DragDrop')
].join('\n')
const core = await import('data:text/javascript;base64,' + Buffer.from(stripTypeScriptTypes(source)).toString('base64'))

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
    }
  }
}

function makeEntryRecord(primaryType, entries) {
  const map = new Map(Object.entries(entries))
  return {
    getType: () => primaryType,
    getTypes: () => [primaryType, ...map.keys()],
    getEntry: type => map.get(type),
    getValue: () => undefined
  }
}

test('allowedDropTypes exposes exact UDMF types for text, links, images and files', () => {
  assert.deepEqual(core.allowedDropTypes(), [
    'general.plain-text',
    'general.hyperlink',
    'general.image',
    'general.file'
  ])
  assert.deepEqual(core.DROP_OPTIONS, { disableDataPrefetch: true })
})

test('extractDropped handles plain text, hyperlinks, HTML plainContent and strips NUL/FFFC', () => {
  const plain = { getType: () => 'general.plain-text', textContent: '第一行\r\n第二\u0000行\uFFFC ' }
  const link = {
    getType: () => 'general.hyperlink',
    url: 'https://example.com/a\uFFFC',
    description: '参考\u0000文档'
  }
  const multiEntryLink = makeEntryRecord('general.hyperlink', {
    'general.hyperlink': { uniformDataType: 'general.hyperlink', url: 'https://jotfinch.app', description: 'https://jotfinch.app' },
    'general.plain-text': { uniformDataType: 'general.plain-text', textContent: 'https://jotfinch.app' }
  })
  const html = { getType: () => 'general.html', plainContent: '  纯文本\u0000兜底  ' }
  const rawString = { getType: () => 'general.text', getValue: () => '原始\uFFFC值' }

  const draft = core.extractDropped([plain, link, multiEntryLink, html, rawString])
  assert.deepEqual(draft.uris, [])
  assert.equal(draft.text, '第一行\n第二行\n参考文档\nhttps://example.com/a\nhttps://jotfinch.app\n纯文本兜底\n原始值')
  assert.equal(core.hasDroppableContent(draft), true)

  const onlyGarbage = core.extractDropped([{ getType: () => 'general.plain-text', textContent: '\u0000\uFFFC  ' }])
  assert.deepEqual(onlyGarbage, { text: '', uris: [] })
  assert.equal(core.hasDroppableContent(onlyGarbage), false)
})

test('extractDropped extracts single and multiple image URIs across legacy and UDS FileUri records', () => {
  const gallery = 'file://media/Photo/101/IMG_001.jpg'
  const docs = 'file://docs/storage/Users/currentUser/Download/scan.png'
  const superhub = 'file://com.huawei.hmos.superhub/data/temp/shot.webp'

  const single = core.extractDropped([
    { getType: () => 'general.image', imageUri: gallery }
  ])
  assert.deepEqual(single, { text: '', uris: [gallery] })

  const multi = core.extractDropped([
    { getType: () => 'general.image', imageUri: gallery },
    { getType: () => 'general.file', uri: docs },
    makeEntryRecord('general.file-uri', {
      'general.file-uri': { uniformDataType: 'general.file-uri', oriUri: superhub, fileType: 'general.webp' }
    }),
    makeEntryRecord('general.file-uri', {
      'general.file-uri': { uniformDataType: 'general.file-uri', oriUri: 'file://media/Video/1.mp4', fileType: 'general.video' }
    }),
    makeEntryRecord('general.file-uri', {
      'general.file-uri': { uniformDataType: 'general.file-uri', oriUri: 'file://docs/Downloads', fileType: 'general.folder' }
    })
  ])
  assert.deepEqual(multi, { text: '', uris: [gallery, docs, superhub] })
})

test('extractDropped handles mixed text + images and rejects self-sandbox and unsafe URIs', () => {
  const good = 'file://media/Photo/202/ok.jpg'
  const testBundle = 'plus.aimo.jotfinchos.test'
  const blocked = [
    'file://plus.aimo.jotfinchos/data/storage/el2/base/files/a.jpg',
    'file://PLUS.AIMO.JOTFINCHOS/data/a.jpg',
    'file:///data/storage/el2/base/files/private.jpg',
    'file://docs/storage/../secret.jpg',
    'file://docs/storage/%2e%2e/secret.jpg',
    'file://docs/storage/evil%00.jpg',
    'https://example.com/remote.jpg'
  ]
  const records = [
    makeEntryRecord('general.plain-text', {
      'general.plain-text': { uniformDataType: 'general.plain-text', textContent: '会议纪要\u0000' }
    }),
    { getType: () => 'general.image', imageUri: good },
    ...blocked.map(uri => ({ getType: () => 'general.image', imageUri: uri }))
  ]
  const draft = core.extractDropped(records)
  assert.equal(draft.text, '会议纪要')
  assert.deepEqual(draft.uris, [good])

  // Test-build bundleName rejects its own sandbox URIs (case-insensitive)
  const testBlocked = [
    'file://plus.aimo.jotfinchos.test/data/storage/el2/base/files/secret.jpg',
    'file://PLUS.AIMO.JOTFINCHOS.TEST/data/secret.jpg'
  ]
  const testDraft = core.extractDropped([
    ...testBlocked.map(uri => makeEntryRecord('general.file-uri', {
      'general.file-uri': { uniformDataType: 'general.file-uri', oriUri: uri, fileType: 'general.jpeg' }
    })),
    { getType: () => 'general.image', imageUri: good }
  ], testBundle)
  assert.deepEqual(testDraft.uris, [good])
})

test('buildTextDragData and buildImageDragData construct valid UDMF payloads for drag-out', () => {
  assert.equal(core.buildTextDragData('  \u0000\uFFFC '), undefined)
  const textData = core.buildTextDragData('选中\u0000片段\uFFFC')
  assert.ok(textData)
  assert.equal(textData.getRecords().length, 1)
  assert.equal(textData.getRecords()[0].getType(), 'general.plain-text')
  assert.equal(textData.getRecords()[0].textContent, '选中片段')

  assert.equal(core.buildImageDragData('   '), undefined)
  const imgData = core.buildImageDragData('file://plus.aimo.jotfinchos/data/files/img.jpg')
  assert.ok(imgData)
  assert.equal(imgData.getRecords()[0].getType(), 'general.image')
  assert.equal(imgData.getRecords()[0].imageUri, 'file://plus.aimo.jotfinchos/data/files/img.jpg')

  const fromPath = core.buildImagePathDragData('/data/storage/el2/base/files/a.jpg')
  assert.ok(fromPath)
  assert.equal(fromPath.getRecords()[0].imageUri, 'file://plus.aimo.jotfinchos/data/storage/el2/base/files/a.jpg')
})

test('loadDropDraft supports async startDataLoading, error signaling, and sync getData fallback', () => {
  let received = null
  let failed = 0
  const asyncEvent = {
    startDataLoading(options) {
      assert.equal(options.progressIndicator, 1)
      options.dataProgressListener({ progress: 50, status: 1 }, null)
      options.dataProgressListener({ progress: 100, status: 0 }, {
        getRecords: () => [{ getType: () => 'general.plain-text', textContent: '来自中转站' }]
      })
      return 'ud-key-1'
    }
  }
  const key = core.loadDropDraft(asyncEvent, 'plus.aimo.jotfinchos', d => { received = d }, () => { failed++ })
  assert.equal(key, 'ud-key-1')
  assert.deepEqual(received, { text: '来自中转站', uris: [] })
  assert.equal(failed, 0)

  // Error/cancel notification from startDataLoading
  const canceledEvent = {
    startDataLoading(options) {
      options.dataProgressListener({ progress: -1, status: 2 }, null)
      return 'ud-key-2'
    }
  }
  core.loadDropDraft(canceledEvent, 'plus.aimo.jotfinchos', () => assert.fail('should not succeed'), () => { failed++ })
  assert.equal(failed, 1)

  // Fallback to synchronous getData when startDataLoading throws
  let fallbackDraft = null
  const fallbackEvent = {
    startDataLoading() { throw new Error('prefetch enabled') },
    getData: () => ({
      getRecords: () => [{ getType: () => 'general.image', imageUri: 'file://media/Photo/1/a.jpg' }]
    })
  }
  core.loadDropDraft(fallbackEvent, 'plus.aimo.jotfinchos', d => { fallbackDraft = d }, () => assert.fail('should not fail'))
  assert.deepEqual(fallbackDraft, { text: '', uris: ['file://media/Photo/1/a.jpg'] })
})

test('importImageUris imports valid URIs transactionally and rolls back atomically on bad image or stale account', async () => {
  const saved = []
  const store = fakeStore(saved)
  const good1 = 'file://media/Photo/1/page1.jpg'
  const good2 = 'file://docs/storage/page2.jpg'

  // Empty list is a no-op
  await core.importImageUris(store, [], () => true, () => assert.fail('empty URIs must not insert'))

  // Happy path
  let inserted = []
  const counts = []
  await core.importImageUris(store, [good1, good2], () => true, pics => { inserted = pics }, n => counts.push(n))
  assert.equal(inserted.length, 2)
  assert.deepEqual(counts, [1, 2])
  assert.deepEqual(saved, [[64, 'image/jpeg'], [64, 'image/jpeg']])
  saved.length = 0

  // Oversized (> 10 MiB) rolls back previously staged first image
  await assert.rejects(
    core.importImageUris(store, [good1, 'file://docs/large.jpg'], () => true, () => assert.fail('must not insert')),
    /10 MiB/
  )
  assert.deepEqual(saved, [])

  // > 64 MP rolls back
  core.mockIo.width = 9000
  core.mockIo.height = 9000
  try {
    await assert.rejects(
      core.importImageUris(store, [good1], () => true, () => assert.fail('must not insert')),
      /6400/
    )
    assert.deepEqual(saved, [])
  } finally {
    core.mockIo.width = 800
    core.mockIo.height = 600
  }

  // Unsupported MIME rolls back
  core.mockIo.mime = 'image/gif'
  try {
    await assert.rejects(
      core.importImageUris(store, [good1], () => true, () => assert.fail('must not insert')),
      /JPEG、PNG 和 WebP/
    )
    assert.deepEqual(saved, [])
  } finally {
    core.mockIo.mime = 'image/jpeg'
  }

  // Undecodable image rolls back
  core.mockIo.failDecode = true
  try {
    await assert.rejects(
      core.importImageUris(store, [good1], () => true, () => assert.fail('must not insert')),
      /corrupt stream/
    )
    assert.deepEqual(saved, [])
  } finally {
    core.mockIo.failDecode = false
  }

  // Self-sandbox URI (including .test bundleName) rolls back
  await assert.rejects(
    core.importImageUris(
      store,
      [good1, 'file://plus.aimo.jotfinchos.test/data/secret.jpg'],
      () => true,
      () => assert.fail('must not insert'),
      () => {},
      'plus.aimo.jotfinchos.test'
    ),
    /无效/
  )
  assert.deepEqual(saved, [])

  // Stale account switch mid-batch rolls back all staged files
  await assert.rejects(
    core.importImageUris(store, [good1, good2], () => true, () => assert.fail('must not insert'), count => {
      if (count === 1) store.space = 'switched-account'
    }),
    /账号/
  )
  assert.deepEqual(saved, [])

  // Cancelled valid() callback mid-batch rolls back
  store.space = 'local'
  await assert.rejects(
    core.importImageUris(store, [good1, good2], () => saved.length < 1, () => assert.fail('must not insert')),
    /取消/
  )
  assert.deepEqual(saved, [])

  // Storage failure inside insert() rolls back
  await assert.rejects(
    core.importImageUris(store, [good1, good2], () => true, () => { throw new Error('disk full') }),
    /disk full/
  )
  assert.deepEqual(saved, [])
})
