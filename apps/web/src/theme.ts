export type ThemeMode = 'system' | 'light' | 'dark'
export type ResolvedTheme = 'light' | 'dark'

export const THEME_KEY = 'jotfinch.theme'
export const THEME_COLORS: Record<ResolvedTheme, string> = {
  light: '#f0f1f3',
  dark: '#141517',
}
export const THEME_ORDER: readonly ThemeMode[] = ['system', 'light', 'dark']
export const THEME_LABELS: Record<ThemeMode, string> = {
  system: '跟随系统',
  light: '浅色',
  dark: '深色',
}

type StorageReader = Pick<Storage, 'getItem'>
type StorageWriter = Pick<Storage, 'setItem'>
type ThemeMediaQuery = {
  matches: boolean
  addEventListener?: (type: 'change', listener: (event: { matches: boolean }) => void) => void
  removeEventListener?: (type: 'change', listener: (event: { matches: boolean }) => void) => void
}
type ThemeDocument = {
  documentElement: { dataset: Record<string, string | undefined> }
  querySelector(selector: string): { setAttribute(name: string, value: string): void } | null
}
type ThemeWindow = {
  localStorage?: Pick<Storage, 'getItem' | 'setItem'>
  matchMedia?: (query: string) => ThemeMediaQuery
}

function defaultStorage(): Storage | undefined {
  try {
    return typeof localStorage !== 'undefined' ? localStorage : undefined
  } catch {
    return undefined
  }
}

export function readTheme(storage: StorageReader | null | undefined = defaultStorage()): ThemeMode {
  try {
    const value = storage?.getItem(THEME_KEY)
    if (value === 'light' || value === 'dark' || value === 'system') return value
  } catch {}
  return 'system'
}

export function saveTheme(mode: ThemeMode, storage: StorageWriter | null | undefined = defaultStorage()) {
  try {
    storage?.setItem(THEME_KEY, mode)
  } catch {}
}

export function resolveTheme(mode: ThemeMode, prefersDark: boolean): ResolvedTheme {
  return mode === 'system' ? (prefersDark ? 'dark' : 'light') : mode
}

export function nextTheme(mode: ThemeMode): ThemeMode {
  return THEME_ORDER[(THEME_ORDER.indexOf(mode) + 1) % THEME_ORDER.length]
}

export function applyTheme(
  mode: ThemeMode,
  doc: ThemeDocument | undefined = typeof document !== 'undefined' ? document : undefined,
  prefersDark = typeof matchMedia === 'function' ? matchMedia('(prefers-color-scheme: dark)').matches : false,
): ResolvedTheme {
  const resolved = resolveTheme(mode, prefersDark)
  if (doc) {
    doc.documentElement.dataset.tone = resolved
    if (mode === 'system') delete doc.documentElement.dataset.theme
    else doc.documentElement.dataset.theme = mode
    doc.querySelector('meta[name="theme-color"]')?.setAttribute('content', THEME_COLORS[resolved])
  }
  return resolved
}

export function initTheme(
  doc: ThemeDocument | undefined = typeof document !== 'undefined' ? document : undefined,
  win: ThemeWindow | undefined = typeof window !== 'undefined' ? window : undefined,
) {
  let storage: StorageReader | undefined
  try {
    storage = win?.localStorage ?? defaultStorage()
  } catch {
    // Browsers may block storage in a restricted context. Still follow the OS.
  }
  const media = win?.matchMedia?.('(prefers-color-scheme: dark)')
  const prefersDark = () => media?.matches ?? false
  applyTheme(readTheme(storage), doc, prefersDark())
  const onChange = (event?: { matches: boolean }) => {
    if (readTheme(storage) === 'system') applyTheme('system', doc, event?.matches ?? prefersDark())
  }
  media?.addEventListener?.('change', onChange)
  return () => media?.removeEventListener?.('change', onChange)
}
