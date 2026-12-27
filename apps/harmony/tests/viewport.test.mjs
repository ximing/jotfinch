import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'

const source = new URL('../entry/src/main/ets/entryability/Viewport.ets', import.meta.url)
const js = stripTypeScriptTypes(readFileSync(source, 'utf8'))
const { projectHinge } = await import('data:text/javascript;base64,' + Buffer.from(js).toString('base64'))
const view = { left: 160, top: 96, width: 1600, height: 1400 }
const vertical = { left: 960, top: 0, width: 12, height: 1856 }
const horizontal = { left: 0, top: 720, width: 1920, height: 16 }

test('hinge projection accounts for window position, safe insets and density', () => {
  assert.deepEqual({ ...projectHinge(view, [vertical], 2) }, { x: 400, width: 6, y: 0, height: 0 })
  assert.deepEqual({ ...projectHinge(view, [horizontal], 2) }, { x: 0, width: 0, y: 312, height: 8 })
})

test('a crease outside the split window does not create a gap', () => {
  for (const crease of [{ ...vertical, left: 159 }, { ...horizontal, left: 1800 },
    { ...vertical, top: 1500 }, { ...horizontal, top: 1496 }]) {
    assert.deepEqual(projectHinge(view, [crease], 2), projectHinge(view, [], 2))
  }
})

test('multiple folds use the one with most room on both sides', () => {
  const nearEdge = { ...vertical, left: 520 }
  assert.equal(projectHinge(view, [nearEdge, vertical], 2).x, 400)
  assert.equal(projectHinge(view, [vertical, nearEdge], 2).x, 400)
  assert.equal(projectHinge(view, [{ ...vertical, width: 0 }], 2).width, 1)
})

test('entry ability respects the system rotation lock switch', () => {
  const manifest = JSON.parse(readFileSync(new URL('../entry/src/main/module.json5', import.meta.url), 'utf8')).module
  const home = manifest.abilities.find(a => a.name === manifest.mainElement)
  assert.equal(home.orientation, 'auto_rotation_restricted')
})

test('a docked keyboard replaces the navigation inset until the keyboard closes', async () => {
  const ability = readFileSync(new URL('EntryAbility.ets', source), 'utf8').replace(/^import .*$/gm, '')
  const adapters = `
    class UIAbility {}
    const display = { isFoldable: () => false }
    const window = { AvoidAreaType: {
      TYPE_SYSTEM: 'system', TYPE_CUTOUT: 'cutout', TYPE_NAVIGATION_INDICATOR: 'nav', TYPE_KEYBOARD: 'ime'
    } }
    const KeyboardAvoidMode = { RESIZE_WITH_CARET: 'resize' }
    export const insets = {}
    const AppStorage = { setOrCreate: (key, value) => { insets[key] = value } }
  `
  const runtime = adapters + js + stripTypeScriptTypes(ability)
  const { default: Entry, insets } = await import('data:text/javascript;base64,' + Buffer.from(runtime).toString('base64'))
  const events = new Map()
  const heights = { system: 20, cutout: 0, nav: 94, ime: 0 }
  const win = {
    setWindowLayoutFullScreen: async () => {},
    getWindowProperties: () => ({ windowRect: view }),
    getUIContext: () => ({ vp2px: () => 2, setKeyboardAvoidMode() {} }),
    on: (name, callback) => events.set(name, callback),
    off: name => events.delete(name),
    getWindowAvoidArea(type) {
      if (!(type in heights)) throw Error('unavailable')
      return {
        topRect: { height: type === 'system' ? 132 : 0 }, bottomRect: { height: heights[type] },
        leftRect: { width: type === 'cutout' ? 36 : 0 }, rightRect: { width: 0 }
      }
    }
  }
  const entry = new Entry()
  await entry.onWindowStageCreate({ getMainWindowSync: () => win, loadContent: async () => {} })
  assert.equal(insets.insetBottom, 47)
  for (const height of [1060, 800, 0, 960]) {
    heights.ime = height
    events.get('avoidAreaChange')()
    assert.deepEqual([insets.insetTop, insets.insetLeft, insets.insetBottom], [66, 18, height ? 0 : 47])
  }
  delete heights.ime
  heights.nav = 64
  events.get('avoidAreaChange')()
  assert.equal(insets.insetBottom, 32)
  entry.onWindowStageDestroy()
  assert.equal(events.size, 0)
})
