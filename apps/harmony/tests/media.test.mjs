import assert from 'node:assert/strict'
import test from 'node:test'
import { readFileSync } from 'node:fs'
import { stripTypeScriptTypes } from 'node:module'

const read = name => readFileSync(new URL('../entry/src/main/ets/' + name + '.ets', import.meta.url), 'utf8')
  .replace(/^import .*$/gm, '')
const bridge = 'const window = { getLastWindow: async context => context.win }\n'
const code = bridge + read('entryability/SharePrivacy') + '\n' + read('editor/PhotoGeometry')
const { SharePrivacy, PhotoGeometry, initialPhoto } = await import(
  'data:text/javascript;base64,' + Buffer.from(stripTypeScriptTypes(code)).toString('base64'))

test('double tap and pinch anchor the touched point and clamp to the fitted image after rotation', () => {
  const g = new PhotoGeometry()
  g.width = 360
  g.height = 640
  g.imageWidth = 4000
  g.imageHeight = 3000
  const origin = initialPhoto()
  const tapped = g.doubleTap(origin, 230, 340)
  assert.deepEqual(tapped, { scale: 2.75, x: -87.5, y: -35 })
  assert.deepEqual(g.doubleTap(tapped, 300, 600), origin)
  const pinched = g.zoom(tapped, 100, 230, 340)
  assert.equal(pinched.scale, 8)
  assert.equal((230 - 180 - pinched.x) / 8, 50)
  assert.equal((340 - 320 - pinched.y) / 8, 20)
  const plus = g.step(origin, true)
  assert.equal(plus.scale, 1.6)
  assert.equal(g.step(plus, false).scale, 1.04)
  assert.deepEqual(g.move(1, 40, 40), origin)
  assert.deepEqual(g.move(2, 500, 500), { scale: 2, x: 180, y: 0 })
  g.width = 640
  g.height = 360
  g.imageWidth = 3000
  g.imageHeight = 4000
  assert.deepEqual(g.move(2, -500, -500), { scale: 2, x: 0, y: -180 })
  assert.deepEqual(g.zoom(pinched, 0.1, 80, 60), origin)
})

function mockWindow(privateMode = false) {
  let enabled = privateMode
  const calls = []
  return {
    calls,
    getWindowProperties() { return { isPrivacyMode: enabled } },
    async setWindowPrivacyMode(on) { calls.push(on); enabled = on }
  }
}

test('a shared draft waits for privacy mode and restores the original flag only if it owns it', async () => {
  const guard = new SharePrivacy()
  const win = mockWindow()
  assert.equal(await guard.protect({ win }), true)
  assert.deepEqual(win.calls, [true])
  const close = guard.close()
  const reopen = guard.protect({ win })
  await close
  assert.equal(await reopen, true)
  assert.equal(win.getWindowProperties().isPrivacyMode, true)
  await guard.close()
  assert.deepEqual(win.calls, [true, false, true, false])
  const already = mockWindow(true)
  assert.ok(await guard.protect({ win: already }))
  await guard.close()
  assert.deepEqual(already.calls, [])
  win.setWindowPrivacyMode = async () => { throw Error('denied') }
  await assert.rejects(guard.protect({ win }), /denied/)
  await guard.close()
})

test('closing a pending share invalidates late window callbacks', async () => {
  const guard = new SharePrivacy()
  const win = mockWindow()
  let resolve
  const ready = new Promise(done => { resolve = done })
  const set = win.setWindowPrivacyMode.bind(win)
  win.setWindowPrivacyMode = async value => { if (value) await ready; await set(value) }
  const attempt = guard.protect({ win })
  await new Promise(done => setImmediate(done))
  const dismiss = guard.close()
  resolve()
  assert.equal(await attempt, false)
  await dismiss
  assert.deepEqual(win.calls, [true, false])
})

test('PhotoGeometry clamps identically for downsampled preview dimensions that preserve aspect ratio', () => {
  const full = new PhotoGeometry()
  const preview = new PhotoGeometry()
  for (const g of [full, preview]) {
    g.width = 390
    g.height = 844
  }
  full.imageWidth = 4000
  full.imageHeight = 3000
  preview.imageWidth = 2048
  preview.imageHeight = 1536
  const origin = initialPhoto()
  assert.deepEqual(preview.doubleTap(origin, 220, 410), full.doubleTap(origin, 220, 410))
  assert.deepEqual(preview.move(4, 900, 900), full.move(4, 900, 900))
})
