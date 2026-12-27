import test from 'node:test'
import assert from 'node:assert/strict'
import { existsSync, readFileSync } from 'node:fs'
import { storageRuntime } from './storage-runtime.mjs'

const { parseCardRoute, uuid } = storageRuntime()

const harmonyDir = new URL('../', import.meta.url)
const entryDir = new URL('../entry/src/main/', import.meta.url)

function hasMediaAsset(name) {
  const dirs = [
    new URL('resources/base/media/', entryDir),
    new URL('AppScope/resources/base/media/', harmonyDir)
  ]
  const exts = ['.png', '.jpg', '.jpeg', '.webp', '.svg', '.json']
  return dirs.some(dir => exts.some(ext => existsSync(new URL(name + ext, dir))))
}

test('shortcuts_config.json conforms to HarmonyOS modulecheck schema and resolves string/media resources', () => {
  const config = JSON.parse(readFileSync(new URL('resources/base/profile/shortcuts_config.json', entryDir), 'utf8'))
  const strings = JSON.parse(readFileSync(new URL('resources/base/element/string.json', entryDir), 'utf8'))
  const appConfig = JSON.parse(readFileSync(new URL('AppScope/app.json5', harmonyDir), 'utf8'))

  const stringMap = new Map(strings.string.map(item => [item.name, item.value]))
  assert.deepEqual(Object.keys(config), ['shortcuts'])
  assert.ok(Array.isArray(config.shortcuts))
  assert.ok(config.shortcuts.length >= 1 && config.shortcuts.length <= 4)
  assert.deepEqual(config.shortcuts.map(s => s.shortcutId), [
    'shortcut_new_note',
    'shortcut_new_task',
    'shortcut_search'
  ])

  const allowedShortcutKeys = new Set(['shortcutId', 'label', 'icon', 'visible', 'wants'])
  const allowedWantKeys = new Set(['bundleName', 'moduleName', 'abilityName', 'parameters'])
  const expectedLabels = {
    shortcut_new_note: '新建备忘',
    shortcut_new_task: '新建待办',
    shortcut_search: '搜索备忘'
  }

  for (const shortcut of config.shortcuts) {
    for (const key of Object.keys(shortcut)) {
      assert.ok(allowedShortcutKeys.has(key), `unexpected shortcut property ${key}`)
    }
    assert.equal(typeof shortcut.shortcutId, 'string')
    assert.ok(Buffer.byteLength(shortcut.shortcutId, 'utf8') <= 63)
    assert.equal(shortcut.shortcutId.startsWith('$string:'), false)

    assert.match(shortcut.label, /^\$string:[0-9a-zA-Z_.]+$/)
    const labelKey = shortcut.label.slice('$string:'.length)
    assert.equal(stringMap.get(labelKey), expectedLabels[shortcut.shortcutId])

    assert.match(shortcut.icon, /^\$media:[0-9a-zA-Z_.]+$/)
    const mediaKey = shortcut.icon.slice('$media:'.length)
    assert.ok(hasMediaAsset(mediaKey), `missing media asset ${mediaKey}`)

    assert.equal(shortcut.visible, true)
    assert.equal(shortcut.wants.length, 1)

    const want = shortcut.wants[0]
    for (const key of Object.keys(want)) {
      assert.ok(allowedWantKeys.has(key), `unexpected want property ${key}`)
    }
    assert.equal(want.bundleName, appConfig.app.bundleName)
    assert.equal(want.moduleName, 'entry')
    assert.equal(want.abilityName, 'EntryAbility')
    assert.equal(typeof want.parameters, 'object')

    // HarmonyOS modulecheck/shortcuts.json strictly requires ASCII string parameter keys & values.
    for (const [k, v] of Object.entries(want.parameters)) {
      assert.match(k, /^[\x00-\x7F]+$/)
      assert.ok(k.length <= 1024)
      assert.equal(typeof v, 'string', `shortcut parameter ${k} must be a string`)
      assert.match(v, /^[\x00-\x7F]*$/)
      assert.ok(v.length <= 1024)
    }
  }
})

test('parseCardRoute handles all launcher shortcut wants cleanly alongside system want parameters', () => {
  const config = JSON.parse(readFileSync(new URL('resources/base/profile/shortcuts_config.json', entryDir), 'utf8'))
  const byId = new Map(config.shortcuts.map(s => [s.shortcutId, s.wants[0].parameters]))

  const systemMeta = {
    'ohos.aafwk.param.callerBundleName': 'com.ohos.sceneboard',
    'ohos.aafwk.param.callerPid': 1234
  }

  assert.deepEqual(parseCardRoute({ ...systemMeta, ...byId.get('shortcut_new_note') }), {
    action: 'newNote', space: '', section: 'all', folder: '', tasks: false, noteId: '', targetBlock: ''
  })
  assert.deepEqual(parseCardRoute({ ...systemMeta, ...byId.get('shortcut_new_task') }), {
    action: 'newTask', space: '', section: 'all', folder: '', tasks: true, noteId: '', targetBlock: ''
  })
  assert.deepEqual(parseCardRoute({ ...systemMeta, ...byId.get('shortcut_search') }), {
    action: 'search', space: '', section: 'all', folder: '', tasks: false, noteId: '', targetBlock: ''
  })
})

test('parseCardRoute parses search, prefilled newNote/newTask, sanitizes text and preserves backward compatibility', () => {
  // Search without and with query
  assert.deepEqual(parseCardRoute({ action: 'search' }), {
    action: 'search', space: '', section: 'all', folder: '', tasks: false, noteId: '', targetBlock: ''
  })
  assert.deepEqual(parseCardRoute(JSON.stringify({
    action: 'search',
    section: 'folder',
    folder: '工作',
    query: '\u0000周会\uFFFC清单'
  })), {
    action: 'search', space: '', section: 'folder', folder: '工作', tasks: false, noteId: '', targetBlock: '',
    query: '周会清单'
  })

  // Prefilled newNote & newTask (IntentsKit / voice / shortcut foreground routes)
  assert.deepEqual(parseCardRoute({
    action: 'newNote',
    section: 'pinned',
    title: '会议\u0000纪要\uFFFC',
    content: '第一项\u0000\n第二项\uFFFC'
  }), {
    action: 'newNote', space: '', section: 'pinned', folder: '', tasks: false, noteId: '', targetBlock: '',
    title: '会议纪要', content: '第一项\n第二项'
  })
  assert.deepEqual(parseCardRoute({
    action: 'newTask',
    title: '买牛奶',
    content: '全脂 2L'
  }), {
    action: 'newTask', space: '', section: 'all', folder: '', tasks: true, noteId: '', targetBlock: '',
    title: '买牛奶', content: '全脂 2L'
  })

  // String tasks flag ("true") is accepted for openLibrary as well
  assert.deepEqual(parseCardRoute({ action: 'openLibrary', tasks: 'true' }), {
    action: 'openLibrary', space: '', section: 'all', folder: '', tasks: true, noteId: '', targetBlock: ''
  })

  // Length caps applied after stripping control characters
  const longRoute = parseCardRoute({
    action: 'newNote',
    query: '\u0000'.repeat(10) + 'q'.repeat(300),
    title: '\uFFFC'.repeat(10) + 't'.repeat(300),
    content: '\u0000'.repeat(10) + 'c'.repeat(25000)
  })
  assert.equal(longRoute.query.length, 200)
  assert.equal(longRoute.title.length, 200)
  assert.equal(longRoute.content.length, 20000)

  // Non-string or empty-after-sanitization optional fields are omitted to preserve exact 7-key legacy shape
  const noteId = uuid()
  assert.deepEqual(parseCardRoute({
    action: 'openNote',
    noteId,
    query: 123,
    title: '\u0000\uFFFC',
    content: { nested: true }
  }), {
    action: 'openNote', space: '', section: 'all', folder: '', tasks: false, noteId, targetBlock: ''
  })

  // Malformed JSON primitives and arrays are rejected safely without throwing
  for (const invalid of ['null', 'true', '123', '"search"', '[]', '', '   ']) {
    assert.equal(parseCardRoute(invalid), undefined)
  }
  assert.equal(parseCardRoute([]), undefined)
  assert.equal(parseCardRoute({ action: 'unknown' }), undefined)
})
