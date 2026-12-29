import { test } from 'node:test'
import assert from 'node:assert/strict'
import {
  THEME_COLORS,
  THEME_KEY,
  applyTheme,
  initTheme,
  nextTheme,
  readTheme,
  resolveTheme,
  saveTheme,
} from '../src/theme'

function createStorage(initial: Record<string, string> = {}) {
  const store = new Map(Object.entries(initial))
  return {
    getItem: (key: string) => store.get(key) ?? null,
    setItem: (key: string, value: string) => {
      store.set(key, value)
    },
  }
}

function createDocument(initialThemeColor = THEME_COLORS.light) {
  const dataset: Record<string, string | undefined> = {}
  let themeColor = initialThemeColor
  return {
    doc: {
      documentElement: { dataset },
      querySelector(selector: string) {
        if (selector !== 'meta[name="theme-color"]') return null
        return {
          setAttribute(name: string, value: string) {
            if (name === 'content') themeColor = value
          },
        }
      },
    },
    get dataset() {
      return dataset
    },
    get themeColor() {
      return themeColor
    },
  }
}

test('readTheme returns valid modes and falls back to system for null or invalid values', () => {
  assert.equal(readTheme(createStorage()), 'system')
  assert.equal(readTheme(createStorage({ [THEME_KEY]: 'light' })), 'light')
  assert.equal(readTheme(createStorage({ [THEME_KEY]: 'dark' })), 'dark')
  assert.equal(readTheme(createStorage({ [THEME_KEY]: 'system' })), 'system')
  assert.equal(readTheme(createStorage({ [THEME_KEY]: 'sepia' })), 'system')
  assert.equal(readTheme(null), 'system')
  assert.equal(
    readTheme({
      getItem() {
        throw Error('denied')
      },
    }),
    'system',
  )
})

test('saveTheme persists mode under device-level THEME_KEY', () => {
  const storage = createStorage()
  saveTheme('dark', storage)
  assert.equal(storage.getItem(THEME_KEY), 'dark')
  assert.equal(readTheme(storage), 'dark')
  saveTheme('light', storage)
  assert.equal(storage.getItem(THEME_KEY), 'light')
  saveTheme('system', storage)
  assert.equal(storage.getItem(THEME_KEY), 'system')
})

test('resolveTheme and nextTheme handle all modes cleanly', () => {
  assert.equal(resolveTheme('light', false), 'light')
  assert.equal(resolveTheme('light', true), 'light')
  assert.equal(resolveTheme('dark', false), 'dark')
  assert.equal(resolveTheme('dark', true), 'dark')
  assert.equal(resolveTheme('system', false), 'light')
  assert.equal(resolveTheme('system', true), 'dark')

  assert.equal(nextTheme('system'), 'light')
  assert.equal(nextTheme('light'), 'dark')
  assert.equal(nextTheme('dark'), 'system')
})

test('applyTheme updates data-theme attribute and meta theme-color', () => {
  const dom = createDocument()

  assert.equal(applyTheme('dark', dom.doc, false), 'dark')
  assert.equal(dom.dataset.theme, 'dark')
  assert.equal(dom.themeColor, '#141517')

  assert.equal(applyTheme('light', dom.doc, true), 'light')
  assert.equal(dom.dataset.theme, 'light')
  assert.equal(dom.themeColor, '#f0f1f3')

  assert.equal(applyTheme('system', dom.doc, true), 'dark')
  assert.equal('theme' in dom.dataset, false)
  assert.equal(dom.themeColor, '#141517')

  assert.equal(applyTheme('system', dom.doc, false), 'light')
  assert.equal('theme' in dom.dataset, false)
  assert.equal(dom.themeColor, '#f0f1f3')
})

test('initTheme applies stored theme and tracks prefers-color-scheme changes in system mode', () => {
  const storage = createStorage()
  const dom = createDocument()
  let prefersDark = false
  const listeners = new Set<(event: { matches: boolean }) => void>()
  const media = {
    get matches() {
      return prefersDark
    },
    addEventListener(_type: 'change', fn: (event: { matches: boolean }) => void) {
      listeners.add(fn)
    },
    removeEventListener(_type: 'change', fn: (event: { matches: boolean }) => void) {
      listeners.delete(fn)
    },
  }
  const emit = (next: boolean) => {
    prefersDark = next
    for (const fn of listeners) fn({ matches: next })
  }

  const dispose = initTheme(dom.doc, {
    localStorage: storage,
    matchMedia: () => media,
  })
  assert.equal('theme' in dom.dataset, false)
  assert.equal(dom.themeColor, '#f0f1f3')

  // System switches to dark while in 'system' mode -> theme-color updates live
  emit(true)
  assert.equal('theme' in dom.dataset, false)
  assert.equal(dom.themeColor, '#141517')
  assert.equal(dom.dataset.tone, 'dark')

  // Explicit light mode ignores system preference changes
  saveTheme('light', storage)
  applyTheme('light', dom.doc, prefersDark)
  assert.equal(dom.dataset.theme, 'light')
  assert.equal(dom.themeColor, '#f0f1f3')
  emit(false)
  emit(true)
  assert.equal(dom.dataset.theme, 'light')
  assert.equal(dom.themeColor, '#f0f1f3')

  // Returning to system mode resumes live media-query updates
  saveTheme('system', storage)
  applyTheme('system', dom.doc, prefersDark)
  assert.equal(dom.themeColor, '#141517')
  emit(false)
  assert.equal(dom.themeColor, '#f0f1f3')

  dispose()
  assert.equal(listeners.size, 0)
})
