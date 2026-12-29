import { test } from 'node:test'
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { THEME_COLORS } from '../src/theme'

const read = (path: string) => readFileSync(new URL(path, import.meta.url), 'utf8')
const pages = '../../harmony/entry/src/main/ets/pages/'

test('light and dark web colors stay aligned with the HarmonyOS palette', () => {
  const native = read(pages + 'Palette.ets')
  const css = read('../src/style.css')
  const names = {
    bg: 'ash', card: 'card', editor: 'paper', text: 'ink', muted: 'muted', accent: 'focus',
    soft: 'active', line: 'line', danger: 'error', glass: 'glass', selected: 'track',
    frame: 'frame', highlight: 'highlight',
  }
  for (const mode of ['light', 'dark'] as const) {
    const palette = native.split('const ' + mode.toUpperCase() + ': Palette = {')[1].split('}')[0]
    const root = css.split(mode === 'light' ? ':root {' : ":root[data-tone='dark'] {")[1].split('}')[0]
    const colors = Object.fromEntries([...palette.matchAll(/(\w+): '(#\w+)'/g)].map(m => [m[1], m[2].toLowerCase()]))
    assert.equal(THEME_COLORS[mode], colors.bg)
    for (const [name, token] of Object.entries(names)) {
      assert.ok(root.includes(`--${token}: ${colors[name]};`), mode + ' ' + name)
    }
  }
})

test('the launcher artwork and shared toolbar symbols use the HarmonyOS paths', () => {
  const bird = read('../../harmony/AppScope/resources/base/media/finch.svg')
  assert.ok(read('../public/finch.svg').includes(bird.slice(bird.indexOf('>') + 1, bird.indexOf('</svg>')).trim()))
  const icons = read('../src/icons.ts')
  const glyphs = read(pages + 'Glyph.ets')
  for (const name of ['ADD', 'PANEL', 'CLOSE', 'DOTS', 'NOTES', 'PIN', 'TRASH', 'FOLDER', 'CIRCLE', 'CHECK']) {
    const path = glyphs.split(`export const ${name} = '`)[1].split("'")[0]
    assert.ok(icons.includes(path), name)
  }
})

test('desktop shortcut sizes, PWA icons and startup colors match the packaged files', () => {
  const ico = readFileSync(new URL('../public/favicon.ico', import.meta.url))
  assert.equal(ico.readUInt16LE(2), 1)
  assert.equal(ico.readUInt16LE(4), 3)
  for (const [i, size] of [16, 32, 48].entries()) {
    assert.equal(ico[6 + 16 * i], size)
    assert.equal(ico[7 + 16 * i], size)
  }
  const manifest = JSON.parse(read('../public/site.webmanifest'))
  assert.equal(manifest.background_color, THEME_COLORS.light)
  assert.equal(manifest.theme_color, THEME_COLORS.light)
  assert.ok(manifest.icons.some((i: { purpose: string }) => i.purpose === 'maskable'))
  for (const icon of manifest.icons) {
    const image = readFileSync(new URL('../public' + icon.src, import.meta.url))
    if (icon.type === 'image/png') assert.equal(icon.sizes, image.readUInt32BE(16) + 'x' + image.readUInt32BE(20))
  }
})
