import test, { after } from 'node:test'
import assert from 'node:assert/strict'
import { existsSync, readFileSync } from 'node:fs'
import { storageRuntime, openDb } from './storage-runtime.mjs'

const runtime = storageRuntime()
const {
  Journal, makeBlock, makeNote, uuid, accountSpace,
  FORM_DIM_1_2, FORM_DIM_2_2, FORM_DIM_2_4, FORM_DIM_4_4,
  activeSpace, buildWidgetPayload, castFormNormal, deleteForm,
  listForms, normalizeDimension, normalizeFormKind, parseCardRoute,
  placeholderPayload, readForm, saveForm, toggleWidgetTask,
  updateFormConfig, updateFormSize, widgetCapacity, refreshAllForms,
  refreshPreviewForm, openWidgetDb, installNativeAdapters
} = runtime

const db = openDb()
after(() => db.close())

function addNote(space, title, blocks, options = {}) {
  const journal = new Journal(db, space)
  const note = makeNote(options.folder ?? '')
  note.pinned = options.pinned ?? false
  note.blocks = [makeBlock('title', title), ...blocks]
  const saved = journal.save(note, false)
  if (options.updatedAt !== undefined) {
    saved.updatedAt = options.updatedAt
    db.executeSync('UPDATE notes SET body=?,stamp=? WHERE space=? AND id=?',
      [JSON.stringify(saved), options.updatedAt, space, saved.id])
    journal.library.put(saved)
  }
  return saved
}

test('form_config.json and module.json5 declare four Huawei-Notes-style cards and edit ability without forbidden imports', () => {
  const entryDir = new URL('../entry/src/main/', import.meta.url)
  const moduleJson = JSON.parse(readFileSync(new URL('module.json5', entryDir), 'utf8'))
  const formConfig = JSON.parse(readFileSync(new URL('resources/base/profile/form_config.json', entryDir), 'utf8'))
  const mainPages = JSON.parse(readFileSync(new URL('resources/base/profile/main_pages.json', entryDir), 'utf8'))
  const lightColors = JSON.parse(readFileSync(new URL('resources/base/element/color.json', entryDir), 'utf8'))
  const darkColors = JSON.parse(readFileSync(new URL('resources/dark/element/color.json', entryDir), 'utf8'))

  const formExt = moduleJson.module.extensionAbilities.find(item => item.name === 'FormAbility')
  const editExt = moduleJson.module.extensionAbilities.find(item => item.name === 'FormEditAbility')
  assert.equal(formExt?.type, 'form')
  assert.equal(formExt?.exported, true)
  assert.equal(formExt?.metadata?.[0]?.resource, '$profile:form_config')
  assert.equal(editExt?.type, 'formEdit')
  assert.equal(editExt?.exported, true)
  assert.ok(mainPages.src.includes('pages/WidgetEdit'))

  assert.deepEqual(formConfig.forms.map(f => f.name), ['notes', 'tasks', 'note', 'quick'])
  assert.equal(formConfig.forms.filter(f => f.isDefault).length, 1)
  for (const form of formConfig.forms) {
    assert.equal(form.uiSyntax, 'arkts')
    assert.equal(form.isDynamic, true)
    assert.equal(form.colorMode, 'auto')
    assert.ok(form.supportDimensions.includes(form.defaultDimension))
    assert.ok(existsSync(new URL(form.src.replace(/^\.\//, ''), entryDir)), `missing card page ${form.src}`)
    if (form.name !== 'quick') {
      assert.equal(form.formConfigAbility, 'ability://FormEditAbility')
    }
  }

  // Every card color token must exist in both light and dark resources.
  const lightNames = new Set(lightColors.color.map(c => c.name))
  const darkNames = new Set(darkColors.color.map(c => c.name))
  for (const name of lightNames) assert.ok(darkNames.has(name), `missing dark color ${name}`)

  // FormExtensionAbility and its transitive data modules must never import backgroundTaskManager.
  for (const file of ['entryability/FormAbility.ets', 'data/WidgetBridge.ets', 'data/WidgetData.ets']) {
    const code = readFileSync(new URL('ets/' + file, entryDir), 'utf8')
    assert.equal(/BackgroundTasksKit|backgroundTaskManager|from ['"][./]+(?:data\/)?Store['"]/.test(code), false,
      `${file} must not reference Store or BackgroundTasksKit`)
  }
})

test('notes, tasks, single-note and quick cards respect size capacity, ordering and checklist rendering', () => {
  const now = new Date(2026, 11, 27, 14, 30).getTime()
  const local = new Journal(db, 'local')
  local.editFolder('', '工作')

  const pinned = addNote('local', '周会清单', [
    makeBlock('check', '同步发布计划'),
    Object.assign(makeBlock('check', '确认设计稿'), { checked: true }),
    makeBlock('bullet', '汇总待办事项'),
    makeBlock('ordered', '检查鸿蒙卡片'),
    makeBlock('ordered', '更新验收说明'),
    { id: uuid(), type: 'image', checked: false, runs: [], attachmentId: uuid() }
  ], { folder: '工作', pinned: true, updatedAt: now - 60000 })

  for (let i = 1; i <= 8; i++) {
    addNote('local', '随手记 ' + i, [
      makeBlock('text', '正文摘要 ' + i),
      makeBlock('check', '子任务 ' + i)
    ], { folder: i % 2 === 0 ? '工作' : '', updatedAt: now - (i + 2) * 3600 * 1000 })
  }

  assert.equal(widgetCapacity('notes', FORM_DIM_2_2), 3)
  assert.equal(widgetCapacity('notes', FORM_DIM_2_4), 3)
  assert.equal(widgetCapacity('notes', FORM_DIM_4_4), 7)
  assert.equal(widgetCapacity('note', FORM_DIM_2_2), 4)
  assert.equal(widgetCapacity('note', FORM_DIM_4_4), 9)

  // Notes card (2x4 & 4x4) puts pinned note first and caps by dimension.
  const notes24 = buildWidgetPayload(db, {
    formId: 'f-notes', kind: 'notes', dimension: FORM_DIM_2_4,
    space: 'local', section: 'all', folder: '', noteId: '', temporary: false
  }, now)
  assert.equal(notes24.heading, '全部备忘')
  assert.equal(notes24.badge, '9')
  assert.equal(notes24.notes.length, 3)
  assert.equal(notes24.notes[0].id, pinned.id)
  assert.equal(notes24.notes[0].pinned, true)
  assert.equal(notes24.notes[0].stamp, '14:29')

  const notes44 = buildWidgetPayload(db, {
    formId: 'f-notes-lg', kind: 'notes', dimension: FORM_DIM_4_4,
    space: 'local', section: 'folder', folder: '工作', noteId: '', temporary: false
  }, now)
  assert.equal(notes44.heading, '工作')
  assert.equal(notes44.notes.length, 5)

  // Tasks card orders incomplete before completed and shows remaining count.
  const tasks24 = buildWidgetPayload(db, {
    formId: 'f-tasks', kind: 'tasks', dimension: FORM_DIM_2_4,
    space: 'local', section: 'all', folder: '', noteId: '', temporary: false
  }, now)
  assert.equal(tasks24.heading, '待办')
  assert.equal(tasks24.tasks.length, 3)
  assert.equal(tasks24.tasks[0].title, '同步发布计划')
  assert.equal(tasks24.tasks[0].checked, false)
  assert.equal(tasks24.tasksRemaining, 9)
  assert.equal(tasks24.badge, '9')

  // Single-note card renders checklists, bullets, ordered numbers and image placeholders.
  const sticky44 = buildWidgetPayload(db, {
    formId: 'f-sticky', kind: 'note', dimension: FORM_DIM_4_4,
    space: 'local', section: 'all', folder: '', noteId: pinned.id, temporary: false
  }, now)
  assert.equal(sticky44.heading, '周会清单')
  assert.equal(sticky44.noteId, pinned.id)
  assert.equal(sticky44.badge, '1')
  assert.deepEqual(sticky44.lines.map(l => [l.kind, l.prefix, l.text, l.checked]), [
    ['check', '', '同步发布计划', false],
    ['check', '', '确认设计稿', true],
    ['text', '• ', '汇总待办事项', false],
    ['text', '1. ', '检查鸿蒙卡片', false],
    ['text', '2. ', '更新验收说明', false],
    ['image', '', '[图片]', false]
  ])

  // Quick card summarizes counts.
  const quick = buildWidgetPayload(db, {
    formId: 'f-quick', kind: 'quick', dimension: FORM_DIM_1_2,
    space: 'local', section: 'all', folder: '', noteId: '', temporary: false
  }, now)
  assert.equal(quick.notesCount, 9)
  assert.equal(quick.tasksRemaining, 9)
  assert.equal(quick.subtitle, '9 条备忘 · 9 项待办')
})

test('desktop checkbox toggle writes to active space RDB, marks dirty for signed-in accounts, and rejects cross-account toggles', () => {
  const account = { server: 'https://jotfinch.aimo.plus', id: uuid(), user: '席铭', email: 'x@aimo.plus', key: uuid() }
  const space = accountSpace(account)
  new Journal(db, 'device').selectSession(JSON.stringify(account), account.server, space, 'local')
  assert.equal(activeSpace(db), space)

  const note = addNote(space, '购物清单', [makeBlock('check', '买牛奶')])
  const blockId = note.blocks[1].id

  // Stale message from local space must be refused.
  assert.equal(toggleWidgetTask(db, JSON.stringify({
    action: 'toggleTask', space: 'local', noteId: note.id, blockId, checked: false
  })), false)
  assert.equal(new Journal(db, space).note(note.id).blocks[1].checked, false)

  // Valid message from current space checks the box and marks note dirty for sync.
  assert.equal(toggleWidgetTask(db, JSON.stringify({
    action: 'toggleTask', space, noteId: note.id, blockId, checked: false
  })), true)
  const journal = new Journal(db, space)
  assert.equal(journal.note(note.id).blocks[1].checked, true)
  assert.ok(journal.dirty().includes(note.id))

  // Switching back to local immediately isolates the pinned card — never exposes account A's note or folder!
  const record = {
    formId: 'f-private', kind: 'note', dimension: FORM_DIM_2_2,
    space, section: 'all', folder: '', noteId: note.id, temporary: false
  }
  saveForm(db, record)
  new Journal(db, 'device').selectSession('', account.server, 'local', space)
  assert.equal(activeSpace(db), 'local')
  const switched = buildWidgetPayload(db, readForm(db, 'f-private'))
  assert.equal(switched.space, 'local')
  assert.notEqual(switched.noteId, note.id)
  assert.notEqual(switched.heading, '购物清单')
  assert.equal(switched.noteMissing, false)
})

test('form lifecycle persistence, config edits, stale form pruning and router parameter parsing work reliably', async () => {
  saveForm(db, {
    formId: '1001', kind: 'notes', dimension: FORM_DIM_2_2,
    space: 'local', section: 'all', folder: '', noteId: '', temporary: true
  })
  assert.equal(readForm(db, '1001').temporary, true)
  castFormNormal(db, '1001')
  assert.equal(readForm(db, '1001').temporary, false)
  updateFormSize(db, '1001', FORM_DIM_4_4)
  assert.equal(readForm(db, '1001').dimension, FORM_DIM_4_4)
  updateFormConfig(db, '1001', 'folder', '工作', '')
  assert.equal(readForm(db, '1001').section, 'folder')
  assert.equal(readForm(db, '1001').folder, '工作')

  // Refresh pushes updates and auto-prunes forms returning 16501001.
  saveForm(db, {
    formId: 'stale-999', kind: 'tasks', dimension: FORM_DIM_2_4,
    space: 'local', section: 'all', folder: '', noteId: '', temporary: false
  })
  const pushed = []
  installNativeAdapters({
    formProvider: {
      getPublishedRunningFormInfos: async () => [],
      updateForm: async (id, binding) => {
        if (id === 'stale-999') {
          const err = new Error('not exist')
          err.code = 16501001
          throw err
        }
        pushed.push({ id, payload: binding.data })
      }
    },
    formBindingData: { createFormBindingData: data => ({ data }) }
  })
  await refreshAllForms({}, db)
  assert.equal(readForm(db, 'stale-999'), undefined)
  assert.ok(pushed.some(item => item.id === '1001' && item.payload.folder === '工作'))

  // Deleted single-note target displays a safe recovery prompt.
  const local = new Journal(db, 'local')
  const gone = addNote('local', '临时便签', [makeBlock('text', '将被删除')])
  gone.deleted = true
  local.save(gone, true)
  const missingPayload = buildWidgetPayload(db, {
    formId: 'f-gone', kind: 'note', dimension: FORM_DIM_2_2,
    space: 'local', section: 'all', folder: '', noteId: gone.id, temporary: false
  })
  assert.equal(missingPayload.noteMissing, true)
  assert.equal(missingPayload.lines.length, 0)

  // Card router parameter parsing handles JSON strings, objects and invalid inputs.
  const noteId = uuid()
  const blockId = uuid()
  assert.deepEqual(parseCardRoute(JSON.stringify({
    action: 'openNote', space: 'local', section: 'folder', folder: '工作', noteId, targetBlock: blockId
  })), {
    action: 'openNote', space: 'local', section: 'folder', folder: '工作', tasks: false, noteId, targetBlock: blockId
  })
  assert.deepEqual(parseCardRoute({ action: 'newTask', section: 'pinned' }), {
    action: 'newTask', space: '', section: 'pinned', folder: '', tasks: true, noteId: '', targetBlock: ''
  })
  assert.equal(parseCardRoute('{"action":"openNote","noteId":"bad"}'), undefined)
  assert.equal(parseCardRoute('not-json'), undefined)
  assert.equal(normalizeFormKind('unknown'), 'notes')
  assert.equal(normalizeDimension('4*4', 'notes'), FORM_DIM_4_4)
  assert.equal(placeholderPayload('x', 'tasks', FORM_DIM_2_4).heading, '待办')

  deleteForm(db, '1001')
  assert.equal(listForms(db).some(f => f.formId === '1001'), false)
})

test('preview form refresh mirrors source config without persisting transient preview IDs, and openWidgetDb skips writes when schema is ready', async () => {
  saveForm(db, {
    formId: 'real-2001', kind: 'notes', dimension: FORM_DIM_2_4,
    space: 'local', section: 'folder', folder: '工作', noteId: '', temporary: false
  })
  const pushed = []
  installNativeAdapters({
    formProvider: {
      getPublishedRunningFormInfos: async () => [],
      updateForm: async (id, binding) => {
        pushed.push({ id, payload: binding.data })
      }
    },
    formBindingData: { createFormBindingData: data => ({ data }) },
    relationalStore: {
      SecurityLevel: { S3: 3 },
      getRdbStore: async () => {
        let writeCalls = 0
        let txCalls = 0
        return {
          executeSync: (sql, args) => {
            writeCalls++
            return db.executeSync(sql, args)
          },
          querySqlSync: (sql, args) => db.querySqlSync(sql, args),
          beginTransaction: () => {
            txCalls++
            return db.beginTransaction()
          },
          commit: () => db.commit(),
          rollBack: () => db.rollBack(),
          getWriteCalls: () => writeCalls,
          getTxCalls: () => txCalls
        }
      }
    }
  })

  await refreshPreviewForm({}, 'real-2001', 'preview-9001', 'notes', FORM_DIM_2_4, db)
  assert.equal(readForm(db, 'preview-9001'), undefined)
  assert.equal(pushed.length, 1)
  assert.equal(pushed[0].id, 'preview-9001')
  assert.equal(pushed[0].payload.folder, '工作')
  assert.equal(pushed[0].payload.heading, '工作')

  const opened = await openWidgetDb({})
  assert.equal(opened.getWriteCalls(), 0)
  assert.equal(opened.getTxCalls(), 0)

  deleteForm(db, 'real-2001')

  // Guard against ArkTS @Component reserved method name warning ('create').
  const indexCode = readFileSync(new URL('../entry/src/main/ets/pages/Index.ets', import.meta.url), 'utf8')
  assert.equal(/\bprivate\s+create\s*\(/.test(indexCode), false)
  assert.ok(/\bprivate\s+compose\s*\(/.test(indexCode))
})
