import test, { after } from 'node:test'
import assert from 'node:assert/strict'
import { existsSync, readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'
import { openDb } from './storage-runtime.mjs'

const entryDir = new URL('../entry/src/main/', import.meta.url)

// Build an isolated runtime that evaluates the real IntentsBridge.ets and
// InsightIntentExecutorImpl.ets sources with mock HarmonyOS kit adapters.
const dataModules = ['Model', 'Sql', 'LibraryIndex', 'Journal', 'Credentials', 'WidgetData', 'SyncWork', 'WidgetBridge', 'IntentsBridge']
const source = [
  ...dataModules.map(name => 'ets/data/' + name + '.ets'),
  'ets/entryability/InsightIntentExecutorImpl.ets'
].map(rel =>
  readFileSync(new URL(rel, entryDir), 'utf8')
    .replace(/^import [^']+from '[^']+'$/gm, '')
    .replace(/^export default class InsightIntentExecutorImpl/m, 'export class InsightIntentExecutorImpl')
).join('\n')

const harness = `
import { randomUUID, createHash } from 'node:crypto'
let relationalStore, formProvider, formBindingData, insightIntent, application
let canIUseImpl = () => true
const appStorageMap = new Map()
const AppStorage = {
  setOrCreate: (k, v) => appStorageMap.set(k, v),
  get: k => appStorageMap.get(k),
  clear: () => appStorageMap.clear()
}
class InsightIntentExecutor {
  context = { instanceId: 1, startAbility: async () => {} }
}
const canIUse = cap => canIUseImpl(cap)
const util = {
  TextDecoder: { create: () => ({ decodeToString: b => Buffer.from(b).toString('utf8') }) },
  generateRandomUUID: randomUUID,
  Base64Helper: class { encodeToStringSync(b) { return Buffer.from(b).toString('base64') } },
  TextEncoder: { create: () => ({ encodeInto: s => Buffer.from(s) }) }
}
const cryptoFramework = {
  createMd(name) {
    const hash = createHash(name)
    return { updateSync: input => hash.update(input.data), digestSync: () => ({ data: hash.digest() }) }
  }
}
export function __setMocks(mocks) {
  if ('relationalStore' in mocks) relationalStore = mocks.relationalStore
  if ('formProvider' in mocks) formProvider = mocks.formProvider
  if ('formBindingData' in mocks) formBindingData = mocks.formBindingData
  if ('insightIntent' in mocks) insightIntent = mocks.insightIntent
  if ('application' in mocks) application = mocks.application
  if ('canIUse' in mocks) canIUseImpl = mocks.canIUse
}
export function __appStorage() {
  return appStorageMap
}
`

const js = harness + stripTypeScriptTypes(source)
const rt = await import('data:text/javascript;base64,' + Buffer.from(js).toString('base64'))

const {
  Journal, makeBlock, makeNote, uuid, digest, activeSpace,
  INSIGHT_INTENT_SYSCAP, VIEW_NOTE_INTENT_NAME, NOTE_ENTITY_NAME,
  bindIntentContext, routeForIntent, parseIntentRoute, executeBackgroundIntent,
  buildSharedNoteIntent, shareNoteIntent, deleteSharedNote, clearSharedIntents,
  InsightIntentExecutorImpl, __setMocks, __appStorage
} = rt

const db = openDb()
after(() => db.close())

function setSignedInAccount(name = '席铭') {
  const account = { server: 'https://jotfinch.aimo.plus', id: uuid(), user: name, email: 'x@aimo.plus', key: uuid() }
  const space = digest(account.server + '/' + account.id)
  new Journal(db, 'device').selectSession(JSON.stringify(account), account.server, space, 'local')
  return { account, space }
}

function resetLocalAccount() {
  new Journal(db, 'device').selectSession('', 'https://jotfinch.aimo.plus', 'local', activeSpace(db))
}

test('insight_intent.json matches HarmonyOS hvigor schema, module.json5 abilities, form_config.json and srcEntry files', () => {
  const intentJson = JSON.parse(readFileSync(new URL('resources/base/profile/insight_intent.json', entryDir), 'utf8'))
  const moduleJson = JSON.parse(readFileSync(new URL('module.json5', entryDir), 'utf8'))
  const formConfig = JSON.parse(readFileSync(new URL('resources/base/profile/form_config.json', entryDir), 'utf8'))

  const allowedRoot = new Set(['insightIntents', 'insightIntentsSrcEntry'])
  for (const key of Object.keys(intentJson)) {
    assert.ok(allowedRoot.has(key), `unexpected root key ${key}`)
  }
  assert.ok(Array.isArray(intentJson.insightIntents))
  assert.ok(intentJson.insightIntents.length >= 5)

  const abilityNames = new Set((moduleJson.module.abilities ?? []).map(a => a.name))
  const formAbilities = new Set((moduleJson.module.extensionAbilities ?? [])
    .filter(a => a.type === 'form')
    .map(a => a.name))
  const formNames = new Set((formConfig.forms ?? []).map(f => f.name))

  const allowedIntentKeys = new Set([
    'intentName', 'domain', 'intentVersion', 'srcEntry', 'uiAbility', 'serviceExtension',
    'uiExtension', 'form', 'displayName', 'displayDescription', 'icon', 'keywords',
    'inputParams', 'outputParams', 'entities'
  ])
  const seenNames = new Set()

  for (const item of intentJson.insightIntents) {
    for (const k of Object.keys(item)) {
      assert.ok(allowedIntentKeys.has(k), `disallowed property ${k} in ${item.intentName}`)
    }
    assert.match(item.intentName, /^[A-Z][a-zA-Z0-9]+$/)
    assert.equal(seenNames.has(item.intentName), false, `duplicate intentName ${item.intentName}`)
    seenNames.add(item.intentName)

    assert.equal(typeof item.domain, 'string')
    assert.ok(item.domain.length > 0)
    assert.match(item.intentVersion, /^(\d+\.){2}\d+$/)

    assert.ok(item.srcEntry.startsWith('./'), `srcEntry must be relative: ${item.srcEntry}`)
    assert.ok(item.srcEntry.endsWith('.ets'), `srcEntry must end with .ets: ${item.srcEntry}`)
    assert.ok(Buffer.byteLength(item.srcEntry, 'utf8') <= 127)
    assert.ok(existsSync(new URL(item.srcEntry.replace(/^\.\//, ''), entryDir)),
      `srcEntry file missing: ${item.srcEntry}`)

    if (item.uiAbility) {
      assert.ok(abilityNames.has(item.uiAbility.ability), `unknown uiAbility ${item.uiAbility.ability}`)
      assert.ok(Array.isArray(item.uiAbility.executeMode) && item.uiAbility.executeMode.length > 0)
      for (const mode of item.uiAbility.executeMode) {
        assert.ok(mode === 'foreground' || mode === 'background', `invalid executeMode ${mode}`)
      }
    }
    if (item.form) {
      assert.ok(formAbilities.has(item.form.ability), `unknown form ability ${item.form.ability}`)
      assert.ok(formNames.has(item.form.formName), `unknown formName ${item.form.formName}`)
    }
    if (item.inputParams !== undefined) {
      assert.ok(Array.isArray(item.inputParams), `inputParams must be an array in ${item.intentName}`)
      for (const entry of item.inputParams) {
        assert.equal(typeof entry, 'object')
        assert.notEqual(entry, null)
      }
    }
  }

  assert.deepEqual(
    intentJson.insightIntents.map(i => i.intentName),
    ['JumpFunctionPage', 'CreateNote', 'CreateTask', 'SearchNotes', 'ViewNote']
  )

  // Verify JumpFunctionPage conforms to HarmonyOS 5.1+ Global Function Search spec.
  const jump = intentJson.insightIntents.find(i => i.intentName === 'JumpFunctionPage')
  assert.equal(jump.domain, 'ToolsDomain')
  assert.equal(jump.intentVersion, '1.0.1')
  assert.deepEqual(jump.uiAbility.executeMode, ['foreground'])
  const pageEnum = jump.inputParams[0].properties.pageId.enum
  assert.deepEqual(pageEnum.map(e => e.value), ['new_note', 'new_task', 'search', 'tasks', 'pinned'])
  for (const entry of pageEnum) {
    assert.ok(entry.displayName.length > 0)
    assert.ok(Array.isArray(entry.keywords) && entry.keywords.length >= 1 && entry.keywords.length <= 5,
      `keywords limit (1..5) violated for ${entry.value}`)
  }

  // Verify ViewNote links to valid FormAbility + note card.
  const viewNote = intentJson.insightIntents.find(i => i.intentName === 'ViewNote')
  assert.deepEqual(viewNote.form, { ability: 'FormAbility', formName: 'note' })

  // IntentsBridge and InsightIntentExecutorImpl must stay decoupled from Store and BackgroundTasksKit.
  for (const rel of ['ets/data/IntentsBridge.ets', 'ets/entryability/InsightIntentExecutorImpl.ets']) {
    const code = readFileSync(new URL(rel, entryDir), 'utf8')
    assert.equal(/BackgroundTasksKit|backgroundTaskManager|from ['"][./]+(?:data\/)?Store['"]/.test(code), false,
      `${rel} must not depend on Store or BackgroundTasksKit`)
  }
})

test('routeForIntent and parseIntentRoute map all JumpFunctionPage IDs and Xiaoyi intents cleanly', () => {
  assert.deepEqual(routeForIntent('JumpFunctionPage', { pageId: 'new_note' }), {
    action: 'newNote', space: '', section: 'all', folder: '', tasks: false,
    noteId: '', targetBlock: '', query: '', title: '', content: ''
  })
  assert.deepEqual(routeForIntent('JumpFunctionPage', { pageId: 'new_task' }), {
    action: 'newTask', space: '', section: 'all', folder: '', tasks: true,
    noteId: '', targetBlock: '', query: '', title: '', content: ''
  })
  assert.deepEqual(routeForIntent('JumpFunctionPage', { pageId: 'search' }), {
    action: 'search', space: '', section: 'all', folder: '', tasks: false,
    noteId: '', targetBlock: '', query: '', title: '', content: ''
  })
  assert.deepEqual(routeForIntent('JumpFunctionPage', { pageId: 'tasks' }), {
    action: 'openLibrary', space: '', section: 'all', folder: '', tasks: true,
    noteId: '', targetBlock: '', query: '', title: '', content: ''
  })
  assert.deepEqual(routeForIntent('JumpFunctionPage', { pageId: 'pinned' }), {
    action: 'openLibrary', space: '', section: 'pinned', folder: '', tasks: false,
    noteId: '', targetBlock: '', query: '', title: '', content: ''
  })
  assert.equal(routeForIntent('JumpFunctionPage', { pageId: 'unknown' }), undefined)
  assert.equal(routeForIntent('JumpFunctionPage', {}), undefined)

  // CreateNote & CreateTask with optional params
  assert.deepEqual(routeForIntent('CreateNote', { title: '会议纪要\n补充', content: '第一点\n第二点', folder: '工作' }), {
    action: 'newNote', space: '', section: 'folder', folder: '工作', tasks: false,
    noteId: '', targetBlock: '', query: '', title: '会议纪要 补充', content: '第一点\n第二点'
  })
  assert.deepEqual(routeForIntent('CreateTask', { content: '下午提交周报', folder: '工作' }), {
    action: 'newTask', space: '', section: 'folder', folder: '工作', tasks: true,
    noteId: '', targetBlock: '', query: '', title: '', content: '下午提交周报'
  })
  // Reserved folder names fall back to all/default
  assert.equal(routeForIntent('CreateNote', { title: '测试', folder: '默认' }).section, 'all')
  assert.equal(routeForIntent('CreateNote', { title: '测试', folder: '默认' }).folder, '')

  // SearchNotes (and ViewSearchPageLocal alias)
  assert.deepEqual(routeForIntent('SearchNotes', { query: '  鸿蒙卡片  ' }), {
    action: 'search', space: '', section: 'all', folder: '', tasks: false,
    noteId: '', targetBlock: '', query: '鸿蒙卡片', title: '', content: ''
  })
  assert.equal(routeForIntent('ViewSearchPageLocal', { query: '备忘' }).query, '备忘')

  // ViewNote supports entityId, noteId, and items[0].entityId
  const id1 = uuid()
  const id2 = uuid()
  const blk = uuid()
  assert.deepEqual(routeForIntent('ViewNote', { entityId: id1, targetBlock: blk, space: 'local' }), {
    action: 'openNote', space: 'local', section: 'all', folder: '', tasks: false,
    noteId: id1, targetBlock: blk, query: '', title: '', content: ''
  })
  assert.equal(routeForIntent('ViewNote', { noteId: id2 }).noteId, id2)
  assert.equal(routeForIntent('ViewNote', { items: [{ entityId: id1 }] }).noteId, id1)
  assert.equal(routeForIntent('ViewNote', { entityId: 'not-a-uuid' }), undefined)
  assert.equal(routeForIntent('UnknownIntent', {}), undefined)

  // parseIntentRoute round-trips serialized routes and rejects invalid payloads
  const serialized = JSON.stringify(routeForIntent('SearchNotes', { query: '周会' }))
  assert.equal(parseIntentRoute(serialized).action, 'search')
  assert.equal(parseIntentRoute(serialized).query, '周会')
  assert.equal(parseIntentRoute('{"action":"openNote","noteId":"bad"}'), undefined)
  assert.equal(parseIntentRoute('not-json'), undefined)
})

test('executeBackgroundIntent persists notes and tasks in active space, validates input, and marks dirty when signed in', () => {
  resetLocalAccount()

  // Empty & oversized validation
  assert.equal(executeBackgroundIntent(db, 'CreateNote', { title: '   ', content: '\n\t' }).code, 400)
  assert.equal(executeBackgroundIntent(db, 'CreateNote', { title: 'a'.repeat(201) }).code, 400)
  assert.equal(executeBackgroundIntent(db, 'CreateNote', { content: 'x'.repeat(20001) }).code, 400)
  assert.equal(executeBackgroundIntent(db, 'CreateTask', { content: '  ' }).code, 400)
  assert.equal(executeBackgroundIntent(db, 'CreateTask', { content: 't'.repeat(501) }).code, 400)
  assert.equal(executeBackgroundIntent(db, 'SearchNotes', { query: 'hello' }).code, -1)

  // Local space CreateNote (multiline splits cleanly into blocks without newlines inside runs)
  const localNoteRes = executeBackgroundIntent(db, 'CreateNote', {
    title: '小艺速记',
    content: '第一行内容\n第二行内容',
    folder: '灵感'
  })
  assert.equal(localNoteRes.code, 0)
  const localJournal = new Journal(db, 'local')
  const savedLocal = localJournal.note(localNoteRes.result.noteId)
  assert.ok(savedLocal)
  assert.equal(savedLocal.folder, '灵感')
  assert.deepEqual(savedLocal.blocks.map(b => [b.type, b.runs[0]?.text]), [
    ['title', '小艺速记'],
    ['text', '第一行内容'],
    ['text', '第二行内容']
  ])
  assert.deepEqual(localJournal.dirty(), [])

  // Signed-in account space: CreateNote and CreateTask mark dirty for cloud sync
  const { space } = setSignedInAccount()
  const signedJournal = new Journal(db, space)
  signedJournal.editFolder('', 'Work')

  const noteRes = executeBackgroundIntent(db, 'CreateNote', {
    content: '首行作为标题\n正文第二行',
    folder: 'work' // case-insensitive match to existing 'Work'
  })
  assert.equal(noteRes.code, 0)
  assert.equal(noteRes.result.space, space)
  assert.equal(noteRes.result.folder, 'Work')
  const savedCloudNote = signedJournal.note(noteRes.result.noteId)
  assert.equal(savedCloudNote.folder, 'Work')
  assert.equal(savedCloudNote.blocks[0].type, 'title')
  assert.equal(savedCloudNote.blocks[0].runs[0].text, '首行作为标题')
  assert.ok(signedJournal.dirty().includes(savedCloudNote.id))

  const taskRes = executeBackgroundIntent(db, 'CreateTask', {
    content: '买咖啡\n发邮件',
    folder: 'Work'
  })
  assert.equal(taskRes.code, 0)
  assert.equal(taskRes.result.taskCount, 2)
  const savedTask = signedJournal.note(taskRes.result.noteId)
  assert.deepEqual(savedTask.blocks.map(b => [b.type, b.checked, b.runs[0]?.text]), [
    ['check', false, '买咖啡'],
    ['check', false, '发邮件']
  ])
  assert.ok(signedJournal.dirty().includes(savedTask.id))
  const taskRows = signedJournal.library.rows({ section: 'all', folder: '', tasks: true, query: '' }, 0, 10)
  assert.ok(taskRows.some(r => r.title === '买咖啡'))
  assert.ok(taskRows.some(r => r.title === '发邮件'))

  resetLocalAccount()
})

test('shareNoteIntent, deleteSharedNote and clearSharedIntents handle SysCap, privacy and unregistered errors gracefully', async () => {
  const calls = []
  __setMocks({
    canIUse: cap => cap === INSIGHT_INTENT_SYSCAP,
    insightIntent: {
      shareIntent: async (_ctx, list) => { calls.push({ op: 'share', list }) },
      deleteEntity: async (_ctx, entityName, ids) => { calls.push({ op: 'deleteEntity', entityName, ids }) },
      deleteIntent: async (_ctx, intentName, ids) => { calls.push({ op: 'deleteIntent', intentName, ids }) }
    }
  })

  const note = makeNote('工作')
  note.pinned = true
  note.blocks = [makeBlock('title', '项目计划'), makeBlock('check', '完成意图接入')]
  const built = buildSharedNoteIntent(note, 'space-a', 1700000000000)
  assert.equal(built.intentName, VIEW_NOTE_INTENT_NAME)
  assert.equal(built.intentVersion, '1.0.1')
  assert.equal(built.identifier, note.id)
  assert.equal(built.intentEntityInfo.entityName, NOTE_ENTITY_NAME)
  assert.equal(built.intentEntityInfo.entityId, note.id)
  assert.equal(built.intentEntityInfo.entityGroupId, 'space-a')
  assert.equal(built.intentEntityInfo.displayName, '项目计划')
  assert.equal(built.intentEntityInfo.isPublicData, false)

  // Normal share succeeds
  assert.equal(await shareNoteIntent({}, note, 'space-a'), true)
  assert.equal(calls.length, 1)
  assert.equal(calls[0].op, 'share')

  // Moving note to trash refuses sharing and deletes previously shared data
  note.deleted = true
  assert.equal(await shareNoteIntent({}, note, 'space-a'), false)
  assert.ok(calls.some(c => c.op === 'deleteEntity' && c.ids[0] === note.id))
  assert.ok(calls.some(c => c.op === 'deleteIntent' && c.ids?.[0] === note.id))

  // Account logout / switch clears all shared intents under ViewNote
  assert.equal(await clearSharedIntents({}), true)
  assert.ok(calls.some(c => c.op === 'deleteIntent' && c.intentName === VIEW_NOTE_INTENT_NAME && c.ids === undefined))

  // Unregistered app (1000101101) never throws
  __setMocks({
    canIUse: () => true,
    insightIntent: {
      shareIntent: async () => { const e = new Error('unregistered'); e.code = 1000101101; throw e },
      deleteEntity: async () => { const e = new Error('unregistered'); e.code = 1000101101; throw e },
      deleteIntent: async () => { const e = new Error('unregistered'); e.code = 1000101101; throw e }
    }
  })
  note.deleted = false
  assert.equal(await shareNoteIntent({}, note, 'space-a'), false)
  assert.equal(await deleteSharedNote({}, note.id), false)
  assert.equal(await clearSharedIntents({}), false)

  // Unsupported SysCap silently no-ops
  __setMocks({ canIUse: () => false })
  assert.equal(await shareNoteIntent({}, note, 'space-a'), false)
  assert.equal(await deleteSharedNote({}, note.id), false)
  assert.equal(await clearSharedIntents({}), false)
})

test('InsightIntentExecutorImpl routes foreground intents without clobbering warm windows and executes background intents with refresh+emit', async () => {
  __appStorage().clear()
  const executor = new InsightIntentExecutorImpl()

  // Cold-start foreground: page not loaded yet -> loads pages/Index and writes cardRoute
  let loadedPaths = []
  const coldStage = {
    getMainWindowSync: () => { throw new Error('window not loaded') },
    loadContent: async path => { loadedPaths.push(path) }
  }
  const coldRes = await executor.onExecuteInUIAbilityForegroundMode('JumpFunctionPage', { pageId: 'pinned' }, coldStage)
  assert.equal(coldRes.code, 0)
  assert.deepEqual(loadedPaths, ['pages/Index'])
  assert.equal(JSON.parse(__appStorage().get('cardRoute')).section, 'pinned')

  // Warm-start foreground: pages/Index already loaded -> does NOT reload content
  loadedPaths = []
  const warmStage = {
    getMainWindowSync: () => ({ getUIContext: () => ({ getRouter: () => ({ getState: () => ({ name: 'Index' }) }) }) }),
    loadContent: async path => { loadedPaths.push(path) }
  }
  const warmRes = await executor.onExecuteInUIAbilityForegroundMode('SearchNotes', { query: '测试' }, warmStage)
  assert.equal(warmRes.code, 0)
  assert.deepEqual(loadedPaths, [])
  assert.deepEqual(JSON.parse(__appStorage().get('cardRoute')).query, '测试')

  // Invalid foreground intent returns code -1
  const badRes = await executor.onExecuteInUIAbilityForegroundMode('JumpFunctionPage', { pageId: 'bad' }, warmStage)
  assert.equal(badRes.code, -1)

  // Background execution opens RDB via module context, saves note, refreshes forms, emits jotfinchChanged
  const emitted = []
  let refreshedForms = 0
  let createdModule = ''
  const fakeDb = {
    executeSync: (sql, args) => db.executeSync(sql, args),
    querySqlSync: (sql, args) => db.querySqlSync(sql, args),
    beginTransaction: () => db.beginTransaction(),
    commit: () => db.commit(),
    rollBack: () => db.rollBack(),
    emit: event => emitted.push(event)
  }
  bindIntentContext(undefined)
  __setMocks({
    application: {
      getApplicationContext: () => ({ kind: 'app' }),
      createModuleContext: async (_app, mod) => { createdModule = mod; return { kind: 'module', mod } }
    },
    relationalStore: {
      SecurityLevel: { S3: 3 },
      getRdbStore: async () => fakeDb
    },
    formProvider: {
      getPublishedRunningFormInfos: async () => { refreshedForms++; return [] },
      updateForm: async () => {}
    },
    formBindingData: {
      createFormBindingData: data => ({ data })
    }
  })

  const bgRes = await executor.onExecuteInUIAbilityBackgroundMode('CreateTask', { content: '后台测试待办' })
  assert.equal(bgRes.code, 0)
  assert.equal(createdModule, 'entry')
  assert.ok(refreshedForms >= 1)
  assert.deepEqual(emitted, ['jotfinchChanged'])
  const created = new Journal(db, activeSpace(db)).note(bgRes.result.noteId)
  assert.ok(created)
  assert.equal(created.blocks[0].type, 'check')
  assert.equal(created.blocks[0].runs[0].text, '后台测试待办')
})
