import { common } from '@kit.AbilityKit'
import { relationalStore } from '@kit.ArkData'
import { insightIntent } from '@kit.IntentsKit'
import { Journal } from './Journal'
import { plain, titleOf } from './LibraryIndex'
import { Block, isId, makeBlock, makeNote, Note } from './Model'
import { activeSpace } from './WidgetData'

export const INSIGHT_INTENT_SYSCAP = 'SystemCapability.AI.InsightIntent'
export const VIEW_NOTE_INTENT_NAME = 'ViewNote'
export const VIEW_NOTE_INTENT_VERSION = '1.0.1'
export const NOTE_ENTITY_NAME = 'Note'

const MAX_TITLE_LENGTH = 200
const MAX_CONTENT_LENGTH = 20000
const MAX_TASK_LENGTH = 500
const MAX_QUERY_LENGTH = 200
const MAX_FOLDER_LENGTH = 60
const MAX_LINES = 500
const RESERVED_FOLDERS: string[] = ['默认', '全部备忘', '已置顶', '最近删除', '未分类']

export type IntentRouteAction = 'openLibrary' | 'openNote' | 'newNote' | 'newTask' | 'search'

export interface IntentRoute {
  action: IntentRouteAction
  space: string
  section: string
  folder: string
  tasks: boolean
  noteId: string
  targetBlock: string
  query: string
  title: string
  content: string
}

export interface IntentExecutionOutcome {
  code: number
  result?: Record<string, Object>
}

interface ExecutedTimeSlots {
  executedStartTime: number
  executedEndTime: number
}

let boundContext: common.Context | undefined = undefined

export function bindIntentContext(context: common.Context | undefined): void {
  boundContext = context
}

export function getBoundIntentContext(): common.Context | undefined {
  return boundContext
}

function readString(param: Record<string, Object> | undefined, key: string): string {
  if (!param) return ''
  const value = param[key]
  return typeof value === 'string' ? value : ''
}

function cleanSingleLine(value: string, maxLen: number): string {
  return value.replace(/\0/g, '').replace(/[\r\n]+/g, ' ').trim().slice(0, maxLen)
}

function cleanMultiline(value: string, maxLen: number): string {
  return value.replace(/\0/g, '').trim().slice(0, maxLen)
}

function cleanFolder(value: string): string {
  const trimmed = value.replace(/\0/g, '').trim()
  if (!trimmed || trimmed.length > MAX_FOLDER_LENGTH || /[\x00-\x1f\x7f-\x9f]/.test(trimmed)) return ''
  if (RESERVED_FOLDERS.includes(trimmed)) return ''
  return trimmed
}

function makeOutcome(code: number, message: string, extras?: Record<string, Object>): IntentExecutionOutcome {
  const result: Record<string, Object> = {}
  result['message'] = message
  if (extras) {
    const keys = Object.keys(extras)
    for (let i = 0; i < keys.length; i++) {
      const k = keys[i]
      result[k] = extras[k]
    }
  }
  return { code, result }
}

function emptyRoute(action: IntentRouteAction): IntentRoute {
  return {
    action: action,
    space: '',
    section: 'all',
    folder: '',
    tasks: action === 'newTask',
    noteId: '',
    targetBlock: '',
    query: '',
    title: '',
    content: ''
  }
}

function extractEntityId(param: Record<string, Object> | undefined): string {
  if (!param) return ''
  const direct = readString(param, 'entityId') || readString(param, 'noteId')
  if (direct) return direct.trim()
  const rawItems = param['items']
  if (Array.isArray(rawItems) && rawItems.length > 0) {
    const first = rawItems[0] as Record<string, Object> | undefined
    if (first && typeof first === 'object') {
      const itemId = first['entityId']
      if (typeof itemId === 'string') return itemId.trim()
      const itemNoteId = first['noteId']
      if (typeof itemNoteId === 'string') return itemNoteId.trim()
    }
  }
  return ''
}

export function routeForIntent(name: string, param?: Record<string, Object>): IntentRoute | undefined {
  if (!name) return undefined

  if (name === 'JumpFunctionPage') {
    const pageId = readString(param, 'pageId').trim()
    if (pageId === 'new_note') {
      return emptyRoute('newNote')
    }
    if (pageId === 'new_task') {
      return emptyRoute('newTask')
    }
    if (pageId === 'search') {
      return emptyRoute('search')
    }
    if (pageId === 'tasks') {
      const route = emptyRoute('openLibrary')
      route.tasks = true
      return route
    }
    if (pageId === 'pinned') {
      const route = emptyRoute('openLibrary')
      route.section = 'pinned'
      return route
    }
    return undefined
  }

  if (name === 'CreateNote') {
    const route = emptyRoute('newNote')
    const folder = cleanFolder(readString(param, 'folder'))
    if (folder) {
      route.section = 'folder'
      route.folder = folder
    }
    route.title = cleanSingleLine(readString(param, 'title'), MAX_TITLE_LENGTH)
    const rawContent = readString(param, 'content') || readString(param, 'text') || readString(param, 'body')
    route.content = cleanMultiline(rawContent, MAX_CONTENT_LENGTH)
    return route
  }

  if (name === 'CreateTask') {
    const route = emptyRoute('newTask')
    const folder = cleanFolder(readString(param, 'folder'))
    if (folder) {
      route.section = 'folder'
      route.folder = folder
    }
    const rawContent = readString(param, 'content') || readString(param, 'title') || readString(param, 'text')
    route.content = cleanSingleLine(rawContent, MAX_TASK_LENGTH)
    return route
  }

  if (name === 'SearchNotes' || name === 'ViewSearchPageLocal') {
    const route = emptyRoute('search')
    route.query = cleanSingleLine(readString(param, 'query') || readString(param, 'keyword'), MAX_QUERY_LENGTH)
    return route
  }

  if (name === 'ViewNote') {
    const noteId = extractEntityId(param)
    if (!isId(noteId)) return undefined
    const route = emptyRoute('openNote')
    route.noteId = noteId
    route.space = readString(param, 'space').trim()
    const rawTarget = readString(param, 'targetBlock').trim()
    if (isId(rawTarget)) route.targetBlock = rawTarget
    return route
  }

  return undefined
}

export function parseIntentRoute(raw: Object | string | undefined): IntentRoute | undefined {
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
  const rawAction = data['action']
  let action: IntentRouteAction
  if (rawAction === 'openLibrary') action = 'openLibrary'
  else if (rawAction === 'openNote') action = 'openNote'
  else if (rawAction === 'newNote') action = 'newNote'
  else if (rawAction === 'newTask') action = 'newTask'
  else if (rawAction === 'search') action = 'search'
  else return undefined

  const rawSection = data['section']
  const section: string = rawSection === 'pinned' ? 'pinned' : rawSection === 'folder' ? 'folder' : 'all'
  const rawFolder = data['folder']
  const folder = section === 'folder' && typeof rawFolder === 'string' ? cleanFolder(rawFolder) : ''
  const resolvedSection = section === 'folder' && !folder ? 'all' : section
  const rawSpace = data['space']
  const space = typeof rawSpace === 'string' ? rawSpace : ''
  const rawNoteId = data['noteId']
  const noteId = typeof rawNoteId === 'string' && isId(rawNoteId) ? rawNoteId : ''
  const rawTarget = data['targetBlock']
  const targetBlock = typeof rawTarget === 'string' && isId(rawTarget) ? rawTarget : ''
  const tasks = data['tasks'] === true || action === 'newTask'
  const query = typeof data['query'] === 'string' ? cleanSingleLine(data['query'], MAX_QUERY_LENGTH) : ''
  const title = typeof data['title'] === 'string' ? cleanSingleLine(data['title'], MAX_TITLE_LENGTH) : ''
  const content = typeof data['content'] === 'string' ? cleanMultiline(data['content'], MAX_CONTENT_LENGTH) : ''

  if (action === 'openNote' && !noteId) return undefined
  return {
    action: action,
    space: space,
    section: resolvedSection,
    folder: folder,
    tasks: tasks,
    noteId: noteId,
    targetBlock: targetBlock,
    query: query,
    title: title,
    content: content
  }
}

function resolveFolder(journal: Journal, requested: string): string {
  const cleaned = cleanFolder(requested)
  if (!cleaned) return ''
  const existing = journal.folders()
  const lower = cleaned.toLowerCase()
  const matched = existing.find((item: string) => item.toLowerCase() === lower)
  return matched ?? cleaned
}

export function executeBackgroundIntent(db: relationalStore.RdbStore, name: string,
  param?: Record<string, Object>): IntentExecutionOutcome {
  if (name !== 'CreateNote' && name !== 'CreateTask') {
    return makeOutcome(-1, '不支持后台执行的意图')
  }

  const space = activeSpace(db)
  const journal = new Journal(db, space)
  const folder = resolveFolder(journal, readString(param, 'folder'))

  if (name === 'CreateNote') {
    const rawTitle = readString(param, 'title').replace(/\0/g, '')
    const rawContent = (readString(param, 'content') || readString(param, 'text') || readString(param, 'body'))
      .replace(/\0/g, '')
    if (rawTitle.trim().length > MAX_TITLE_LENGTH) {
      return makeOutcome(400, '备忘标题超出长度限制')
    }
    if (rawContent.length > MAX_CONTENT_LENGTH) {
      return makeOutcome(400, '备忘内容超出长度限制')
    }
    const title = rawTitle.replace(/[\r\n]+/g, ' ').trim()
    const lines = rawContent.split(/\r?\n/)
      .map((line: string) => line.trim())
      .filter((line: string) => line.length > 0)
    if (!title && !lines.length) {
      return makeOutcome(400, '备忘内容不能为空')
    }
    if (lines.length > MAX_LINES) {
      return makeOutcome(400, '备忘段落数量超出限制')
    }

    const blocks: Block[] = []
    if (title) {
      blocks.push(makeBlock('title', title))
      for (let i = 0; i < lines.length; i++) {
        blocks.push(makeBlock('text', lines[i]))
      }
    } else {
      blocks.push(makeBlock('title', lines[0].slice(0, MAX_TITLE_LENGTH)))
      if (lines[0].length > MAX_TITLE_LENGTH) {
        blocks.push(makeBlock('text', lines[0].slice(MAX_TITLE_LENGTH)))
      }
      for (let i = 1; i < lines.length; i++) {
        blocks.push(makeBlock('text', lines[i]))
      }
    }

    const note = makeNote(folder)
    note.blocks = blocks
    const saved = journal.save(note, true)
    const extras: Record<string, Object> = {}
    extras['noteId'] = saved.id
    extras['space'] = space
    extras['title'] = titleOf(saved)
    extras['folder'] = saved.folder
    return makeOutcome(0, '备忘已保存', extras)
  }

  // CreateTask
  const rawTask = (readString(param, 'content') || readString(param, 'title') || readString(param, 'text'))
    .replace(/\0/g, '')
  if (rawTask.length > MAX_CONTENT_LENGTH) {
    return makeOutcome(400, '待办内容超出长度限制')
  }
  const taskLines = rawTask.split(/\r?\n/)
    .map((line: string) => line.trim())
    .filter((line: string) => line.length > 0)
  if (!taskLines.length) {
    return makeOutcome(400, '待办内容不能为空')
  }
  if (taskLines.length > MAX_LINES || taskLines.some((line: string) => line.length > MAX_TASK_LENGTH)) {
    return makeOutcome(400, '单条待办超出长度限制')
  }

  const note = makeNote(folder)
  note.blocks = taskLines.map((line: string) => makeBlock('check', line))
  const saved = journal.save(note, true)
  const extras: Record<string, Object> = {}
  extras['noteId'] = saved.id
  extras['space'] = space
  extras['title'] = titleOf(saved)
  extras['folder'] = saved.folder
  extras['taskCount'] = taskLines.length
  return makeOutcome(0, '待办已添加', extras)
}

export function canUseInsightIntent(): boolean {
  try {
    return canIUse(INSIGHT_INTENT_SYSCAP)
  } catch (_) {
    return false
  }
}

export function buildSharedNoteIntent(note: Note, space: string,
  now: number = Date.now()): insightIntent.InsightIntent | undefined {
  if (!note || note.deleted || !isId(note.id)) return undefined
  const visible = note.blocks.map(plain).filter((line: string) => line.length > 0)
  if (!visible.length) return undefined

  const title = titleOf(note)
  const summary = (visible.slice(1, 4).join('  ') || note.folder || 'Jotfinch 备忘').slice(0, 140)
  const keywords: string[] = []
  if (note.folder) keywords.push(note.folder.slice(0, 40))
  if (note.blocks.some((b: Block) => b.type === 'check')) keywords.push('待办')
  if (note.pinned) keywords.push('置顶')
  keywords.push('备忘')

  const executedAt = Number.isFinite(note.updatedAt) && note.updatedAt > 0 ? note.updatedAt : now
  const timeSlots: ExecutedTimeSlots = {
    executedStartTime: executedAt,
    executedEndTime: executedAt
  }
  const actionInfo: insightIntent.IntentActionInfo = {}
  actionInfo['actionMode'] = 'EXECUTED'
  actionInfo['executedTimeSlots'] = timeSlots

  const entityInfo: insightIntent.IntentEntityInfo = {
    entityId: note.id,
    entityName: NOTE_ENTITY_NAME
  }
  entityInfo['entityGroupId'] = space || 'local'
  entityInfo['displayName'] = title
  entityInfo['description'] = summary
  entityInfo['keywords'] = keywords.slice(0, 5)
  entityInfo['metadataModificationTime'] = executedAt
  entityInfo['isPublicData'] = false

  return {
    intentName: VIEW_NOTE_INTENT_NAME,
    intentVersion: VIEW_NOTE_INTENT_VERSION,
    identifier: note.id,
    intentActionInfo: actionInfo,
    intentEntityInfo: entityInfo
  }
}

export async function shareNoteIntent(context: common.BaseContext | undefined, note: Note,
  space: string): Promise<boolean> {
  if (!context || !canUseInsightIntent()) return false
  if (note.deleted) {
    await deleteSharedNote(context, note.id)
    return false
  }
  const shared = buildSharedNoteIntent(note, space)
  if (!shared) return false
  try {
    await insightIntent.shareIntent(context, [shared])
    return true
  } catch (_) {
    // Unregistered dev/test builds (1000101101) or quota limits (1000101104)
    // must silently no-op and never disrupt local note persistence.
    return false
  }
}

export async function deleteSharedNote(context: common.BaseContext | undefined, noteId: string): Promise<boolean> {
  if (!context || !isId(noteId) || !canUseInsightIntent()) return false
  let ok = false
  try {
    await insightIntent.deleteEntity(context, NOTE_ENTITY_NAME, [noteId])
    ok = true
  } catch (_) { /* Ignore unregistered or service unavailable errors. */ }
  try {
    await insightIntent.deleteIntent(context, VIEW_NOTE_INTENT_NAME, [noteId])
    ok = true
  } catch (_) { /* Ignore unregistered or service unavailable errors. */ }
  return ok
}

export async function clearSharedIntents(context: common.BaseContext | undefined): Promise<boolean> {
  if (!context || !canUseInsightIntent()) return false
  try {
    await insightIntent.deleteIntent(context, VIEW_NOTE_INTENT_NAME)
    return true
  } catch (_) {
    return false
  }
}
