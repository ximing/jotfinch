import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import { storageRuntime, openDb } from './storage-runtime.mjs'

const { Journal, backfillIndex, makeNote, makeBlock, targetOf, uuid } = storageRuntime()
const all = { section: 'all', folder: '', tasks: false, query: '' }

const ocrSource = readFileSync(new URL('../entry/src/main/ets/data/ImageTextIndex.ets', import.meta.url), 'utf8')
  .replace(/^import [^']+from '[^']+'$/gm, '')
const { OcrQueue, OcrServiceError } = await import(
  'data:text/javascript;base64,' + Buffer.from(stripTypeScriptTypes(ocrSource)).toString('base64')
)

function imageBlock(attachmentId) {
  return { ...makeBlock('image'), attachmentId }
}

function deferred() {
  let resolve, reject
  const promise = new Promise((res, rej) => { resolve = res; reject = rej })
  return { promise, resolve, reject }
}

test('schema creates OCR tables and backfillIndex populates note_images for upgraded databases', async t => {
  const db = openDb()
  t.after(() => db.close())
  const tables = []
  const cursor = db.querySqlSync("SELECT name FROM sqlite_master WHERE type='table' AND name IN ('image_ocr','note_images') ORDER BY name")
  while (cursor.goToNextRow()) tables.push(cursor.getString(0))
  cursor.close()
  assert.deepEqual(tables, ['image_ocr', 'note_images'])

  // Simulate an existing installation where notes and cards exist, but note_images does not.
  const img = uuid()
  const legacy = {
    ...makeNote('账单'),
    updatedAt: 100,
    rev: 1,
    blocks: [makeBlock('title', '报销单'), imageBlock(img)]
  }
  db.executeSync("INSERT INTO notes VALUES (?,?,?,'','',0,0,?,0,?)",
    ['local', legacy.id, JSON.stringify(legacy), legacy.folder, legacy.updatedAt])
  db.executeSync("INSERT INTO cards VALUES (?,?,?,?,?,?,?,?,?,?,?)",
    ['local', legacy.id, legacy.updatedAt, 0, 0, legacy.folder, '报销单', '图片', 0, '账单', '报销单'])
  db.executeSync("INSERT INTO words VALUES (?,?,?,?)", ['local', legacy.id, '报销单\n图片', '报销单\n图片'])

  const j = new Journal(db, 'local')
  assert.deepEqual(j.library.missingOcrIds(10), [])
  await backfillIndex(db)
  assert.deepEqual(j.library.missingOcrIds(10), [img])
})

test('note_images tracks add, replace, remove, and delete while leaving text-only edits untouched', t => {
  const db = openDb()
  t.after(() => db.close())
  const j = new Journal(db, 'local')
  const img1 = uuid()
  const img2 = uuid()
  const img3 = uuid()

  const first = j.save({
    ...makeNote(),
    blocks: [makeBlock('title', '白板照片'), imageBlock(img1), imageBlock(img2)]
  }, false)
  assert.deepEqual(j.library.missingOcrIds(10).sort(), [img1, img2].sort())

  // Text-only edit must not rewrite note_images.
  const write = db.executeSync
  const imageWrites = []
  db.executeSync = (sql, args) => {
    if (/\bnote_images\b/.test(sql)) imageWrites.push(sql)
    return write(sql, args)
  }
  const textEdit = structuredClone(first)
  textEdit.blocks[0].runs[0].text = '白板照片（会议）'
  const second = j.save(textEdit, false)
  assert.equal(imageWrites.length, 0)
  db.executeSync = write

  // Replace img2 with img3 and remove img1.
  const swapped = structuredClone(second)
  swapped.blocks = [swapped.blocks[0], { ...swapped.blocks[2], attachmentId: img3 }]
  const third = j.save(swapped, false)
  assert.deepEqual(j.library.missingOcrIds(10), [img3])

  // Deleting the note removes its image from live missingOcrIds.
  j.save({ ...third, deleted: true }, true)
  assert.deepEqual(j.library.missingOcrIds(10), [])

  // Restoring brings it back for indexing.
  j.save({ ...j.note(third.id), deleted: false }, true)
  assert.deepEqual(j.library.missingOcrIds(10), [img3])
})

test('OCR search hits notes, renders [图片识字] excerpt, and targetOf locates matched image block', t => {
  const db = openDb()
  t.after(() => db.close())
  const j = new Journal(db, 'local')
  const img1 = uuid()
  const img2 = uuid()
  const block1 = imageBlock(img1)
  const block2 = imageBlock(img2)

  const saved = j.save({
    ...makeNote('财务'),
    blocks: [makeBlock('title', '三月凭证'), makeBlock('text', '出差记录'), block1, block2]
  }, false)
  j.library.putOcr(img1, '高铁电子客票\n北京南站 -> 上海虹桥')
  j.library.putOcr(img2, '增值税专用发票\n金额 100%_TOTAL 888.50元')

  // Case-insensitive + literal % and _ matching in OCR text.
  const q = { ...all, query: '100%_total' }
  assert.deepEqual(j.library.matches(q), { total: 1, remaining: 0 })
  const rows = j.library.rows(q, 0, 10)
  assert.equal(rows.length, 1)
  assert.equal(rows[0].id, saved.id)
  assert.match(rows[0].summary, /^\[图片识字\] .*100%_TOTAL/)

  // targetOf finds block2 (second image) when text blocks do not match.
  const lookup = id => j.library.ocrText(id)
  assert.equal(targetOf(saved, rows[0], '100%_total', lookup), block2.id)
  assert.equal(targetOf(saved, rows[0], '上海虹桥', lookup), block1.id)
  // Text match takes precedence over OCR match when both could exist.
  assert.equal(targetOf(saved, rows[0], '出差', lookup), saved.blocks[1].id)
  // Backwards compatibility when ocrLookup is omitted.
  assert.equal(targetOf(saved, rows[0], '100%_total'), '')
  assert.equal(targetOf(saved, rows[0], '出差'), saved.blocks[1].id)

  // Normal text match keeps regular text excerpt rather than [图片识字].
  const textRows = j.library.rows({ ...all, query: '出差' }, 0, 10)
  assert.equal(textRows.length, 1)
  assert.doesNotMatch(textRows[0].summary, /^\[图片识字\]/)

  // Folder match still falls back to folder name when neither body nor OCR matches.
  const folderRows = j.library.rows({ ...all, query: '财务' }, 0, 10)
  assert.equal(folderRows.length, 1)
  assert.equal(folderRows[0].summary, '财务')

  // Already-indexed images are excluded from missingOcrIds.
  assert.deepEqual(j.library.missingOcrIds(10), [])
})

test('OCR search and missingOcrIds enforce strict space/account isolation', t => {
  const db = openDb()
  t.after(() => db.close())
  const local = new Journal(db, 'local')
  const acctA = new Journal(db, 'acct-a')
  const acctB = new Journal(db, 'acct-b')

  // Reuse the exact same note ID and attachment ID across spaces to verify key isolation.
  const sharedNoteId = uuid()
  const sharedImg = uuid()
  const sharedBlock = imageBlock(sharedImg)
  const base = {
    id: sharedNoteId, rev: 1, updatedAt: 50, folder: '', pinned: false, deleted: false,
    blocks: [makeBlock('title', '扫描件'), sharedBlock]
  }
  local.save({ ...structuredClone(base), rev: 0 }, false)
  acctA.pull({ cursor: 1, more: false, notes: [structuredClone(base)] })
  acctB.pull({ cursor: 1, more: false, notes: [structuredClone(base)] })

  acctA.library.putOcr(sharedImg, '机密合同编号 A-9981')

  const q = { ...all, query: 'A-9981' }
  assert.equal(acctA.library.matches(q).total, 1)
  assert.equal(local.library.matches(q).total, 0)
  assert.equal(acctB.library.matches(q).total, 0)
  assert.equal(acctA.library.ocrText(sharedImg), '机密合同编号 A-9981')
  assert.equal(local.library.ocrText(sharedImg), '')
  assert.equal(acctB.library.ocrText(sharedImg), '')
  assert.deepEqual(acctA.library.missingOcrIds(10), [])
  assert.deepEqual(local.library.missingOcrIds(10), [sharedImg])
  assert.deepEqual(acctB.library.missingOcrIds(10), [sharedImg])
})

test('missingOcrIds deduplicates shared images, honors limit, and skips empty-indexed images', t => {
  const db = openDb()
  t.after(() => db.close())
  const j = new Journal(db, 'local')
  const dup = uuid()
  const doneEmpty = uuid()
  const liveOnly = uuid()
  const deletedOnly = uuid()

  j.save({ ...makeNote(), blocks: [makeBlock('title', 'n1'), imageBlock(dup), imageBlock(doneEmpty)] }, false)
  j.save({ ...makeNote(), blocks: [makeBlock('title', 'n2'), imageBlock(dup), imageBlock(liveOnly)] }, false)
  const trashed = j.save({ ...makeNote(), blocks: [makeBlock('title', 'n3'), imageBlock(deletedOnly)] }, false)
  j.save({ ...trashed, deleted: true }, true)

  j.library.putOcr(doneEmpty, '')

  const allMissing = j.library.missingOcrIds(10)
  assert.equal(allMissing.length, 2)
  assert.deepEqual(allMissing.slice().sort(), [dup, liveOnly].sort())
  assert.equal(j.library.missingOcrIds(1).length, 1)
})

test('OcrQueue runs single-flight, stores empty for unreadable images, skips undownloaded files, and respects account switch cancellation', async t => {
  const db = openDb()
  t.after(() => db.close())
  const acctA = new Journal(db, 'acct-a')
  const acctB = new Journal(db, 'acct-b')

  const imgA1 = '00000000-0000-4000-8000-000000000001'
  const imgA2 = '00000000-0000-4000-8000-000000000002'
  const imgMissing = '00000000-0000-4000-8000-000000000003'
  const imgEmpty = '00000000-0000-4000-8000-000000000004'
  const imgB1 = '00000000-0000-4000-8000-000000000005'

  acctA.save({
    ...makeNote(),
    blocks: [makeBlock('title', 'A1'), imageBlock(imgA1), imageBlock(imgA2), imageBlock(imgMissing), imageBlock(imgEmpty)]
  }, false)
  acctB.save({
    ...makeNote(),
    blocks: [makeBlock('title', 'B1'), imageBlock(imgB1)]
  }, false)

  const gateA1 = deferred()
  let inFlight = 0
  let maxInFlight = 0
  let initCount = 0
  let releaseCount = 0
  const recognized = []

  const existing = new Set([`/a/${imgA1}`, `/a/${imgA2}`, `/a/${imgEmpty}`, `/b/${imgB1}`])
  const driver = {
    supported: () => true,
    exists: async path => existing.has(path),
    init: async () => { initCount++; return true },
    recognize: async path => {
      inFlight++
      maxInFlight = Math.max(maxInFlight, inFlight)
      recognized.push(path)
      try {
        if (path === `/a/${imgA1}`) {
          await gateA1.promise
          return '不该写入的旧账号文字'
        }
        if (path === `/a/${imgEmpty}`) return ''
        if (path === `/b/${imgB1}`) return '新账号收据 2026'
        return '其他图片文字'
      } finally {
        inFlight--
      }
    },
    release: async () => { releaseCount++ }
  }

  const queue = new OcrQueue(driver, { yieldMs: 0 })
  let updatesA = 0
  let updatesB = 0

  queue.schedule('acct-a', acctA, id => `/a/${id}`, () => { updatesA++ })
  // Wait until imgA1 has entered recognize().
  await new Promise(resolve => setTimeout(resolve, 10))
  assert.equal(inFlight, 1)

  // Account switches to acct-b while imgA1 is still in flight.
  queue.schedule('acct-b', acctB, id => `/b/${id}`, () => { updatesB++ })
  gateA1.resolve()
  await queue.idle()

  assert.equal(maxInFlight, 1)
  assert.equal(updatesA, 0)
  assert.equal(acctA.library.ocrText(imgA1), '')
  assert.equal(acctA.library.matches({ ...all, query: '旧账号' }).total, 0)
  // imgA1 was cancelled before write, so acctA still considers it missing.
  assert.ok(acctA.library.missingOcrIds(10).includes(imgA1))

  // acctB completed cleanly after acctA released.
  assert.equal(updatesB, 1)
  assert.equal(acctB.library.ocrText(imgB1), '新账号收据 2026')
  assert.equal(acctB.library.matches({ ...all, query: '2026' }).total, 1)
  assert.equal(initCount, 2)
  assert.equal(releaseCount, 2)

  // Now index acctA completely (including empty image and undownloaded imgMissing).
  gateA1.promise = Promise.resolve()
  let updatesA2 = 0
  const driver2 = {
    supported: () => true,
    exists: async path => existing.has(path),
    init: async () => true,
    recognize: async path => {
      if (path === `/a/${imgEmpty}`) throw new Error('corrupt image')
      if (path === `/a/${imgA1}`) return '旧账号后来恢复'
      if (path === `/a/${imgA2}`) return ''
      return '新下载的图片文字'
    },
    release: async () => {}
  }
  const queue2 = new OcrQueue(driver2, { yieldMs: 0 })
  queue2.schedule('acct-a', acctA, id => `/a/${id}`, () => { updatesA2++ })
  await queue2.idle()

  // imgA1 indexed with text (triggers 1 update), imgA2 & imgEmpty stored '' (no retry), imgMissing skipped.
  assert.equal(updatesA2, 1)
  assert.deepEqual(acctA.library.missingOcrIds(10), [imgMissing])

  // Once imgMissing finishes downloading, re-scheduling indexes it.
  existing.add(`/a/${imgMissing}`)
  queue2.schedule('acct-a', acctA, id => `/a/${id}`, () => { updatesA2++ })
  await queue2.idle()
  assert.equal(updatesA2, 2)
  assert.deepEqual(acctA.library.missingOcrIds(10), [])
  assert.equal(acctA.library.matches({ ...all, query: '新下载' }).total, 1)

  // Explicit cancel() while an image is in-flight prevents writing and notifying.
  const imgCancel = '00000000-0000-4000-8000-000000000006'
  acctB.save({ ...makeNote(), blocks: [makeBlock('title', 'B2'), imageBlock(imgCancel)] }, false)
  const gateCancel = deferred()
  let cancelUpdates = 0
  const queue3 = new OcrQueue({
    supported: () => true,
    exists: async () => true,
    init: async () => true,
    recognize: async () => {
      await gateCancel.promise
      return '取消后不应写入'
    },
    release: async () => {}
  }, { yieldMs: 0 })
  queue3.schedule('acct-b', acctB, id => `/b/${id}`, () => { cancelUpdates++ })
  await new Promise(resolve => setTimeout(resolve, 10))
  queue3.cancel()
  gateCancel.resolve()
  await queue3.idle()
  assert.equal(cancelUpdates, 0)
  assert.equal(acctB.library.ocrText(imgCancel), '')
  assert.deepEqual(acctB.library.missingOcrIds(10), [imgCancel])
})

test('OcrQueue no-ops when unsupported and preserves unindexed rows on transient service errors', async t => {
  const db = openDb()
  t.after(() => db.close())
  const j = new Journal(db, 'local')
  const img = uuid()
  j.save({ ...makeNote(), blocks: [makeBlock('title', '票据'), imageBlock(img)] }, false)

  let initCalled = false
  const unsupported = new OcrQueue({
    supported: () => false,
    exists: async () => true,
    init: async () => { initCalled = true; return true },
    recognize: async () => 'x',
    release: async () => {}
  }, { yieldMs: 0 })
  unsupported.schedule('local', j, id => `/local/${id}`, () => {})
  await unsupported.idle()
  assert.equal(initCalled, false)
  assert.deepEqual(j.library.missingOcrIds(10), [img])

  let released = false
  const transientErr = new OcrQueue({
    supported: () => true,
    exists: async () => true,
    init: async () => true,
    recognize: async () => { throw new OcrServiceError('busy') },
    release: async () => { released = true }
  }, { yieldMs: 0 })
  transientErr.schedule('local', j, id => `/local/${id}`, () => {})
  await transientErr.idle()
  assert.equal(released, true)
  // Transient service error must not poison image_ocr with ''.
  assert.deepEqual(j.library.missingOcrIds(10), [img])
})
