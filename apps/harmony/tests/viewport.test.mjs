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
