import { relationalStore } from '@kit.ArkData'
import { Account, digest } from './Credentials'
import { Journal } from './Journal'
import { Filter, FolderItem, plain, Preview, titleOf } from './LibraryIndex'
import { Block, isId, Note } from './Model'
import { atomic, execute, scan } from './Sql'

export type FormKind = 'notes' | 'tasks' | 'note' | 'quick'

export const FORM_DIM_1_2 = 1
export const FORM_DIM_2_2 = 2
export const FORM_DIM_2_4 = 3
export const FORM_DIM_4_4 = 4

export interface FormRecord {
  formId: string
  kind: FormKind
  dimension: number
  space: string
  section: string
  folder: string
  noteId: string
  temporary: boolean
}

export interface WidgetNoteRow {
  id: string
  title: string
  summary: string
  stamp: string
  folder: string
  tint: string
  pinned: boolean
  hasChecks: boolean
}

export interface WidgetTaskRow {
  id: string
  blockId: string
  title: string
  source: string
  checked: boolean
}

export interface WidgetNoteLine {
  blockId: string
  kind: string
  text: string
  checked: boolean
  prefix: string
}

export interface WidgetPayload {
  formId: string
  kind: string
  dimension: number
  space: string
  heading: string
  subtitle: string
  badge: string
  section: string
  folder: string
  noteId: string
  noteTint: string
  notePinned: boolean
  noteMissing: boolean
  notesCount: number
  tasksRemaining: number
  notes: WidgetNoteRow[]
  tasks: WidgetTaskRow[]
  lines: WidgetNoteLine[]
  updatedAt: number
}

export type CardRouteAction = 'openLibrary' | 'openNote' | 'newNote' | 'newTask' | 'search'

export interface CardRoute {
  action: CardRouteAction
  space: string
  section: string
  folder: string
  tasks: boolean
  noteId: string
  targetBlock: string
  query?: string
  title?: string
  content?: string
}

export interface CardMessage {
  action: string
  space: string
  noteId: string
  blockId: string
  checked: boolean
}

const WIDGET_TINTS: string[] = ['#6459ED', '#3ABFA9', '#59B65A', '#ED6347', '#A954D7', '#E8B807']

export function widgetTint(folder: string): string {
  if (!folder) return WIDGET_TINTS[5]
  let sum = 0
  for (const char of folder) {
    let code = char.codePointAt(0) ?? 0
    if (code < 128) {
      sum += code
      continue
    }
    const prefix = code < 2048 ? 192 : code < 65536 ? 224 : 240
    for (let bytes = prefix === 192 ? 1 : prefix === 224 ? 2 : 3; bytes > 0; bytes--) {
      sum += 128 + (code & 63)
      code >>= 6
    }
    sum += code + prefix
  }
  return WIDGET_TINTS[sum % WIDGET_TINTS.length]
}

export function widgetStamp(ms: number, now: number = Date.now()): string {
  if (!Number.isFinite(ms) || ms <= 0) return ''
  const d = new Date(ms)
  const today = new Date(now)
  if (today.toDateString() === d.toDateString()) {
    return d.getHours().toString().padStart(2, '0') + ':' + d.getMinutes().toString().padStart(2, '0')
  }
  const prefix = today.getFullYear() === d.getFullYear() ? '' : d.getFullYear().toString() + '年'
  return prefix + (d.getMonth() + 1).toString() + '月' + d.getDate().toString() + '日'
}

export function normalizeFormKind(name: string | undefined): FormKind {
  if (name === 'tasks' || name === 'note' || name === 'quick' || name === 'notes') return name
  return 'notes'
}

export function defaultDimensionFor(kind: FormKind): number {
  if (kind === 'quick') return FORM_DIM_1_2
  if (kind === 'note') return FORM_DIM_2_2
  return FORM_DIM_2_4
}

export function normalizeDimension(value: number | string | undefined, kind: FormKind): number {
  if (typeof value === 'number' && Number.isInteger(value) && value >= FORM_DIM_1_2 && value <= FORM_DIM_4_4) {
    return value
  }
  if (typeof value === 'string') {
    const trimmed = value.trim()
    if (trimmed === '1*2' || trimmed === '1') return FORM_DIM_1_2
    if (trimmed === '2*2' || trimmed === '2') return FORM_DIM_2_2
    if (trimmed === '2*4' || trimmed === '3') return FORM_DIM_2_4
    if (trimmed === '4*4' || trimmed === '4') return FORM_DIM_4_4
  }
  return defaultDimensionFor(kind)
}

export function widgetCapacity(kind: FormKind, dimension: number): number {
  if (kind === 'quick') return 0
  if (kind === 'note') return dimension === FORM_DIM_4_4 ? 9 : 4
  if (dimension === FORM_DIM_4_4) return 7
  return 3
}

function formatBadge(count: number): string {
  if (!Number.isFinite(count) || count <= 0) return '0'
  return count > 99 ? '99+' : String(count)
}

export function activeSpace(db: relationalStore.RdbStore): string {
  const meta = new Journal(db, 'device')
  const selected = meta.get('account')
  if (!selected) return 'local'
  try {
    const account = JSON.parse(selected) as Account
    if (account && typeof account.server === 'string' && typeof account.id === 'string' && account.server && account.id) {
      return digest(account.server + '/' + account.id)
    }
  } catch (_) {
    // Fall back to local space if account metadata is malformed.
  }
  return 'local'
}

export function saveForm(db: relationalStore.RdbStore, record: FormRecord): void {
  if (!record.formId) return
  const section = ['all', 'pinned', 'folder'].includes(record.section) ? record.section : 'all'
  const folder = section === 'folder' ? record.folder : ''
  const noteId = record.kind === 'note' && isId(record.noteId) ? record.noteId : ''
  execute(db, 'INSERT OR REPLACE INTO forms VALUES (?,?,?,?,?,?,?,?)', [
    record.formId, record.kind, normalizeDimension(record.dimension, record.kind),
    record.space || 'local', section, folder, noteId, Number(record.temporary)
  ])
}

export function readForm(db: relationalStore.RdbStore, formId: string): FormRecord | undefined {
  if (!formId) return undefined
  let result: FormRecord | undefined = undefined
  scan(db, 'SELECT formId,kind,dimension,space,section,folder,noteId,temporary FROM forms WHERE formId=?', [formId],
    (row: string[]) => {
      const kind = normalizeFormKind(row[1])
      result = {
        formId: row[0],
        kind: kind,
        dimension: normalizeDimension(Number(row[2]), kind),
        space: row[3] || 'local',
        section: ['all', 'pinned', 'folder'].includes(row[4]) ? row[4] : 'all',
        folder: row[5] || '',
        noteId: row[6] || '',
        temporary: row[7] === '1'
      }
    })
  return result
}

export function listForms(db: relationalStore.RdbStore): FormRecord[] {
  const records: FormRecord[] = []
  scan(db, 'SELECT formId,kind,dimension,space,section,folder,noteId,temporary FROM forms ORDER BY formId', [],
    (row: string[]) => {
      const kind = normalizeFormKind(row[1])
      records.push({
        formId: row[0],
        kind: kind,
        dimension: normalizeDimension(Number(row[2]), kind),
        space: row[3] || 'local',
        section: ['all', 'pinned', 'folder'].includes(row[4]) ? row[4] : 'all',
        folder: row[5] || '',
        noteId: row[6] || '',
        temporary: row[7] === '1'
      })
    })
  return records
}

export function deleteForm(db: relationalStore.RdbStore, formId: string): void {
  if (!formId) return
  execute(db, 'DELETE FROM forms WHERE formId=?', [formId])
}

export function castFormNormal(db: relationalStore.RdbStore, formId: string): void {
  if (!formId) return
  execute(db, 'UPDATE forms SET temporary=0 WHERE formId=?', [formId])
}

export function updateFormSize(db: relationalStore.RdbStore, formId: string, dimension: number): FormRecord | undefined {
  const existing = readForm(db, formId)
  if (!existing) return undefined
  existing.dimension = normalizeDimension(dimension, existing.kind)
  saveForm(db, existing)
  return existing
}

export function updateFormConfig(db: relationalStore.RdbStore, formId: string,
  section: string, folder: string, noteId: string): FormRecord | undefined {
  let updated: FormRecord | undefined = undefined
  atomic(db, () => {
    const existing = readForm(db, formId)
    if (!existing) return
    const space = activeSpace(db)
    const nextSection = ['all', 'pinned', 'folder'].includes(section) ? section : 'all'
    existing.space = space
    existing.section = existing.kind === 'note' || existing.kind === 'quick' ? 'all' : nextSection
    existing.folder = existing.section === 'folder' ? folder : ''
    existing.noteId = existing.kind === 'note' && isId(noteId) ? noteId : ''
    existing.temporary = false
    saveForm(db, existing)
    updated = existing
  })
  return updated
}

export function placeholderPayload(formId: string, kind: FormKind, dimension: number): WidgetPayload {
  const dim = normalizeDimension(dimension, kind)
  const heading = kind === 'tasks' ? '待办' : kind === 'note' ? '便签' : kind === 'quick' ? 'Jotfinch' : '全部备忘'
  return {
    formId: formId,
    kind: kind,
    dimension: dim,
    space: '',
    heading: heading,
    subtitle: '',
    badge: '0',
    section: 'all',
    folder: '',
    noteId: '',
    noteTint: WIDGET_TINTS[5],
    notePinned: false,
    noteMissing: false,
    notesCount: 0,
    tasksRemaining: 0,
    notes: [],
    tasks: [],
    lines: [],
    updatedAt: 0
  }
}

function sectionHeading(section: string, folder: string, tasks: boolean): string {
  if (section === 'pinned') return tasks ? '置顶待办' : '已置顶'
  if (section === 'folder') return folder || '默认'
  return tasks ? '待办' : '全部备忘'
}

function extractNoteLines(note: Note, limit: number): WidgetNoteLine[] {
  const lines: WidgetNoteLine[] = []
  let skippedTitle = false
  let orderedIndex = 0
  for (const block of note.blocks) {
    if (block.type === 'ordered') orderedIndex++
    else orderedIndex = 0
    const text = plain(block)
    if (!text) continue
    if (!skippedTitle) {
      skippedTitle = true
      // Keep the first block in the body if it is an actionable checklist item.
      if (block.type !== 'check') continue
    }
    let kind = 'text'
    let prefix = ''
    let display = text
    if (block.type === 'check') {
      kind = 'check'
    } else if (block.type === 'image') {
      kind = 'image'
      display = '[图片]'
    } else if (block.type === 'bullet') {
      prefix = '• '
    } else if (block.type === 'ordered') {
      prefix = orderedIndex.toString() + '. '
    }
    lines.push({
      blockId: block.id,
      kind: kind,
      text: display.slice(0, 120),
      checked: block.type === 'check' ? block.checked : false,
      prefix: prefix
    })
    if (lines.length >= limit) break
  }
  return lines
}

export function buildWidgetPayload(db: relationalStore.RdbStore, record: FormRecord,
  now: number = Date.now()): WidgetPayload {
  const space = activeSpace(db)
  const journal = new Journal(db, space)
  const sameSpace = !record.space || record.space === space
  const counts = journal.library.counts()
  const allTasks = journal.library.matches({ section: 'all', folder: '', tasks: true, query: '' })
  const payload = placeholderPayload(record.formId, record.kind, record.dimension)
  payload.space = space
  payload.notesCount = counts.all
  payload.tasksRemaining = allTasks.remaining
  payload.updatedAt = now

  let section = sameSpace ? record.section : 'all'
  let folder = sameSpace && section === 'folder' ? record.folder : ''
  if (section === 'folder' && !counts.folders.some((item: FolderItem) => item.name === folder)) {
    section = 'all'
    folder = ''
  }
  payload.section = section
  payload.folder = folder

  if (record.kind === 'quick') {
    payload.heading = 'Jotfinch'
    payload.subtitle = counts.all + ' 条备忘 · ' + allTasks.remaining + ' 项待办'
    payload.badge = formatBadge(allTasks.remaining)
    return payload
  }

  if (record.kind === 'notes') {
    const filter: Filter = { section: section, folder: folder, tasks: false, query: '' }
    const total = journal.library.matches(filter).total
    const limit = widgetCapacity('notes', record.dimension)
    const rows = journal.library.rows(filter, 0, limit)
    payload.heading = sectionHeading(section, folder, false)
    payload.subtitle = total + ' 条备忘'
    payload.badge = formatBadge(total)
    payload.notes = rows.map((row: Preview): WidgetNoteRow => ({
      id: row.id,
      title: row.title,
      summary: row.summary,
      stamp: widgetStamp(row.updatedAt, now),
      folder: row.folder || '默认',
      tint: widgetTint(row.folder),
      pinned: row.pinned,
      hasChecks: row.hasChecks
    }))
    return payload
  }

  if (record.kind === 'tasks') {
    const filter: Filter = { section: section, folder: folder, tasks: true, query: '' }
    const matches = journal.library.matches(filter)
    const limit = widgetCapacity('tasks', record.dimension)
    const rows = journal.library.rows(filter, 0, limit)
    payload.heading = sectionHeading(section, folder, true)
    payload.subtitle = matches.remaining + ' 项未完成'
    payload.badge = formatBadge(matches.remaining)
    payload.tasks = rows.map((row: Preview): WidgetTaskRow => ({
      id: row.id,
      blockId: row.target,
      title: row.title,
      source: row.summary,
      checked: row.checked
    }))
    return payload
  }

  // Single-note sticky widget
  const pinnedId = sameSpace && isId(record.noteId) ? record.noteId : ''
  let target: Note | undefined = undefined
  if (pinnedId) {
    const candidate = journal.note(pinnedId)
    if (candidate && !candidate.deleted) {
      target = candidate
    } else {
      payload.noteMissing = true
      payload.heading = '原备忘已移出'
      payload.subtitle = '长按编辑卡片重新选择'
      return payload
    }
  } else {
    const first = journal.library.rows({ section: 'all', folder: '', tasks: false, query: '' }, 0, 1)[0]
    if (first) target = journal.note(first.id)
  }

  if (!target) {
    payload.heading = '便签'
    payload.subtitle = '暂无备忘'
    return payload
  }

  const limit = widgetCapacity('note', record.dimension)
  payload.noteId = target.id
  payload.heading = titleOf(target)
  payload.subtitle = widgetStamp(target.updatedAt, now)
  payload.folder = target.folder || '默认'
  payload.noteTint = widgetTint(target.folder)
  payload.notePinned = target.pinned
  payload.lines = extractNoteLines(target, limit)
  const checkCount = target.blocks.filter((b: Block) => b.type === 'check' && !b.checked && plain(b).length > 0).length
  payload.badge = checkCount > 0 ? formatBadge(checkCount) : ''
  return payload
}

export function toggleWidgetTask(db: relationalStore.RdbStore, rawMessage: string): boolean {
  if (!rawMessage) return false
  let parsed: CardMessage
  try {
    parsed = JSON.parse(rawMessage) as CardMessage
  } catch (_) {
    return false
  }
  if (!parsed || parsed.action !== 'toggleTask') return false
  const currentSpace = activeSpace(db)
  if (typeof parsed.space !== 'string' || parsed.space !== currentSpace) return false
  if (!isId(parsed.noteId) || !isId(parsed.blockId) || typeof parsed.checked !== 'boolean') return false
  const journal = new Journal(db, currentSpace)
  return journal.checkTask(parsed.noteId, parsed.blockId, !parsed.checked)
}

const ROUTE_QUERY_MAX = 200
const ROUTE_TITLE_MAX = 200
const ROUTE_CONTENT_MAX = 20000

function sanitizeRouteText(value: Object | undefined, maxLength: number): string {
  if (typeof value !== 'string') return ''
  return value.replace(/[\u0000\uFFFC]/g, '').slice(0, maxLength)
}

export function parseCardRoute(raw: Object | string | undefined): CardRoute | undefined {
  if (raw === undefined || raw === null) return undefined
  let data: Record<string, Object>
  if (typeof raw === 'string') {
    if (!raw.trim()) return undefined
    try {
      data = JSON.parse(raw) as Record<string, Object>
    } catch (_) {
      return undefined
    }
  } else if (typeof raw === 'object') {
    data = raw as Record<string, Object>
  } else {
    return undefined
  }
  if (!data || typeof data !== 'object' || Array.isArray(data)) return undefined
  const rawAction = data['action']
  let action: CardRouteAction
  if (rawAction === 'openLibrary') action = 'openLibrary'
  else if (rawAction === 'openNote') action = 'openNote'
  else if (rawAction === 'newNote') action = 'newNote'
  else if (rawAction === 'newTask') action = 'newTask'
  else if (rawAction === 'search') action = 'search'
  else return undefined
  const rawSection = data['section']
  const section: string = rawSection === 'pinned' ? 'pinned' : rawSection === 'folder' ? 'folder' : 'all'
  const rawFolder = data['folder']
  const folder = section === 'folder' && typeof rawFolder === 'string' ? rawFolder : ''
  const rawSpace = data['space']
  const space = typeof rawSpace === 'string' ? rawSpace : ''
  const rawNoteId = data['noteId']
  const noteId = typeof rawNoteId === 'string' && isId(rawNoteId) ? rawNoteId : ''
  const rawTarget = data['targetBlock']
  const targetBlock = typeof rawTarget === 'string' && isId(rawTarget) ? rawTarget : ''
  const tasks = data['tasks'] === true || data['tasks'] === 'true' || action === 'newTask'
  if (action === 'openNote' && !noteId) return undefined
  const query = sanitizeRouteText(data['query'], ROUTE_QUERY_MAX)
  const title = sanitizeRouteText(data['title'], ROUTE_TITLE_MAX)
  const content = sanitizeRouteText(data['content'], ROUTE_CONTENT_MAX)
  const route: CardRoute = { action, space, section, folder, tasks, noteId, targetBlock }
  if (query) route.query = query
  if (title) route.title = title
  if (content) route.content = content
  return route
}
