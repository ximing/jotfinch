import { stripTypeScriptTypes } from 'node:module'
import { DatabaseSync } from 'node:sqlite'
import { readFileSync } from 'node:fs'

// Run the actual queue/history logic and SQL with small adapters for the
// device's UUID generator, digest, and RDB result cursor.
const modules = ['Model', 'Workspace', 'Sql', 'LibraryIndex', 'Journal', 'Credentials', 'Network',
  'WidgetData', 'WidgetBridge', 'ImageTextIndex', 'IntentsBridge', 'SyncWork', 'Store']
const source = [...modules.map(name => 'data/' + name), 'editor/Editing', 'editor/Transfer'].map(name =>
  readFileSync(new URL('../entry/src/main/ets/' + name + '.ets', import.meta.url), 'utf8')
    .replace(/^import [^']+from '[^']+'$/gm, '')
).join('\n')
const adapter = `
import { randomUUID, createHash, randomBytes } from 'node:crypto'
let asset, http, fs, relationalStore, networks, workScheduler, backgroundTaskManager
let image, systemShare, picker, photoAccessHelper, pasteboard, fileUri, zlib
let textRecognition = { init: async () => false, recognizeText: async () => ({ value: '' }), release: async () => {} }
let insightIntent = {
  shareIntent: async () => {},
  deleteEntity: async () => {},
  deleteIntent: async () => {}
}
let formProvider = {
  updateForm: async () => {},
  getPublishedRunningFormInfos: async () => [],
  getPublishedRunningFormInfoById: async () => { throw new Error('missing') }
}
let formBindingData = {
  createFormBindingData: data => ({ data })
}
export function installNativeAdapters(adapters) {
  ;({ asset, http, fs, relationalStore, networks, workScheduler, backgroundTaskManager,
    image, systemShare, picker, photoAccessHelper, pasteboard, fileUri, zlib } = adapters)
  if (adapters.formProvider) formProvider = adapters.formProvider
  if (adapters.formBindingData) formBindingData = adapters.formBindingData
  if (adapters.textRecognition) textRecognition = adapters.textRecognition
  if (adapters.insightIntent) insightIntent = adapters.insightIntent
}
const canIUse = cap => cap !== 'SystemCapability.AI.OCR.TextRecognition' && cap !== 'SystemCapability.AI.InsightIntent'
const util = {
  TextDecoder: { create: () => ({ decodeToString: b => Buffer.from(b).toString('utf8') }) },
  generateRandomUUID: randomUUID,
  Base64Helper: class { encodeToStringSync(b) { return Buffer.from(b).toString('base64') } },
  TextEncoder: { create: () => ({ encodeInto: s => Buffer.from(s) }) }
}
const cryptoFramework = {
  createRandom: () => ({ generateRandomSync: n => ({ data: randomBytes(n) }) }),
  createMd(name) {
    const hash = createHash(name)
    return { updateSync: input => hash.update(input.data), digestSync: () => ({ data: hash.digest() }) }
  }
}
`
const js = adapter + stripTypeScriptTypes(source)
const runtime = await import('data:text/javascript;base64,' + Buffer.from(js).toString('base64'))

export function storageRuntime() {
  return runtime
}

export function openDb(file = ':memory:') {
  const sqlite = new DatabaseSync(file)
  const db = {
    executeSync: (sql, args = []) => sqlite.prepare(sql).run(...args),
    querySqlSync(sql, args = []) {
      const rows = sqlite.prepare(sql).all(...args)
      let i = -1
      return {
        columnCount: rows.length ? Object.keys(rows[0]).length : 0,
        goToNextRow: () => ++i < rows.length,
        getString: column => String(Object.values(rows[i])[column]),
        close() {}
      }
    },
    beginTransaction: () => sqlite.exec('BEGIN IMMEDIATE'),
    commit: () => sqlite.exec('COMMIT'),
    rollBack: () => sqlite.exec('ROLLBACK'),
    close: () => sqlite.close()
  }
  runtime.createSchema(db)
  return db
}

export function keychain(values) {
  const name = query => query.get('ALIAS').toString()
  return {
    Tag: { ALIAS: 'ALIAS', SECRET: 'SECRET' }, ReturnType: {}, Accessibility: {}, SyncType: {}, ConflictResolution: {},
    addSync: attrs => values.set(name(attrs), attrs),
    querySync: query => values.has(name(query)) ? [values.get(name(query))] : [],
    removeSync: query => values.delete(name(query))
  }
}
