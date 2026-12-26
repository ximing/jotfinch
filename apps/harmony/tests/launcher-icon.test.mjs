import test from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'

const read = path => readFileSync(new URL('../' + path, import.meta.url))
const json = path => JSON.parse(read(path))
const media = ref => {
  assert.match(ref, /^\$media:[a-z_]+$/)
  return 'AppScope/resources/base/media/' + ref.slice('$media:'.length)
}

test('launcher uses shared PNG layers, including a transparent startup mark', () => {
  const app = json('AppScope/app.json5').app
  const entry = json('entry/src/main/module.json5').module
  const home = entry.abilities.find(a => a.name === entry.mainElement)
  assert.equal(home.icon, app.icon)
  const layers = json(media(app.icon) + '.json')['layered-image']
  assert.notEqual(layers.foreground, layers.background)
  assert.equal(home.startWindowIcon, layers.foreground)
  const inspect = ref => {
    const png = read(media(ref) + '.png')
    assert.equal(png.subarray(0, 8).toString('hex'), '89504e470d0a1a0a')
    assert.equal(png.toString('ascii', 12, 16), 'IHDR')
    const size = png.readUInt32BE(16)
    assert.equal(size, png.readUInt32BE(20))
    assert.ok(size >= 216)
    return { size, colorType: png[25] }
  }
  const foreground = inspect(layers.foreground)
  const background = inspect(layers.background)
  assert.equal(foreground.size, background.size)
  assert.equal(foreground.colorType, 6, 'foreground must have an alpha channel')
  assert.equal(background.colorType, 2, 'paper is opaque RGB')
})
