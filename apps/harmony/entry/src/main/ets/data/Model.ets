import { util } from '@kit.ArkTS'

export interface Run {
  text: string
  bold: boolean
  size: string
}

export interface Block {
  id: string
  type: string
  checked: boolean
  runs: Run[]
  attachmentId?: string
}

export interface Note {
  id: string
  rev: number
  updatedAt: number
  folder: string
  pinned: boolean
  deleted: boolean
  blocks: Block[]
}

export interface Version {
  id: string
  seq: number
  savedAt: number
  title: string
}

export interface Operation {
  opId: string
  note: Note
  base?: Note
}

export interface Page {
  cursor: number
  notes: Note[]
  more: boolean
  checkpoint?: string
  reset?: boolean
}

export function uuid(): string {
  return util.generateRandomUUID().toLowerCase()
}

export function makeBlock(type: string = 'text', text: string = ''): Block {
  const runs: Run[] = []
  if (text) {
    runs.push({ text: text, bold: false, size: 'm' })
  }
  return { id: uuid(), type: type, checked: false, runs: runs }
}

export function makeNote(folder: string = ''): Note {
  return {
    id: uuid(), rev: 0, updatedAt: Date.now(), folder: folder, pinned: false, deleted: false,
    blocks: [makeBlock('title')]
  }
}

export function copyNote(note: Note): Note {
  // Keep the saved snapshot detached from a mutable editor without a
  // full JSON round trip for every keystroke.
  const blocks = note.blocks.map((item: Block): Block => {
    const block: Block = {
      id: item.id, type: item.type, checked: item.checked,
      runs: item.runs.map((r: Run): Run => { return { text: r.text, size: r.size, bold: r.bold } })
    }
    if (item.attachmentId !== undefined) block.attachmentId = item.attachmentId
    return block
  })
  return { id: note.id, rev: note.rev, updatedAt: note.updatedAt, folder: note.folder,
    pinned: note.pinned, deleted: note.deleted, blocks: blocks }
}

// Only encode potentially large strings. JSON.stringify has already escaped
// unpaired surrogates, so each remaining code unit uses at most three bytes.
export function fitsNoteBudget(body: string): boolean {
  const limit = 4 * 1024 * 1024
  return body.length * 3 <= limit ||
    (body.length <= limit && util.TextEncoder.create().encodeInto(body).byteLength <= limit)
}

export function isId(value: string): boolean {
  return typeof value === 'string' &&
    /^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/.test(value)
}

export const BUNDLE_NAME = 'plus.aimo.jotfinchos'
export const MAX_BLOCKS = 20000
const MAX_RUNS = 10000
const TYPES: string[] = ['text', 'title', 'heading', 'ordered', 'bullet', 'check', 'image']

export function validate(note: Note): void {
  if (!isId(note.id) || !Number.isSafeInteger(note.rev) || note.rev < 0 ||
    !Number.isSafeInteger(note.updatedAt) || note.updatedAt < 0 || typeof note.folder !== 'string' ||
    typeof note.pinned !== 'boolean' || typeof note.deleted !== 'boolean' || !Array.isArray(note.blocks) ||
    !note.blocks.length || note.blocks.length > MAX_BLOCKS) {
    throw new Error('备忘格式错误或段落过多')
  }
  if (note.folder.length > 1024 || note.folder.includes('\0')) throw new Error('文件夹名称过长或包含无效字符')
  const ids = new Set<string>()
  for (const block of note.blocks) {
    if (Array.isArray(block.runs) && block.runs.length > MAX_RUNS) throw new Error('单段样式过多，请拆分段落')
    if (!isId(block.id) || ids.has(block.id) || !TYPES.includes(block.type) || typeof block.checked !== 'boolean' ||
      !Array.isArray(block.runs) || (block.type === 'image' && !block.attachmentId) ||
      (block.attachmentId !== undefined && !isId(block.attachmentId))) {
      throw new Error('段落格式错误')
    }
    ids.add(block.id)
    for (const run of block.runs) {
      if (typeof run.text !== 'string' || /[\r\n\0]/.test(run.text) || typeof run.bold !== 'boolean' ||
        !['s', 'm', 'l'].includes(run.size)) {
        throw new Error('文本格式错误')
      }
    }
  }
}

function sameBlock(a: Block, b: Block): boolean {
  return a.id === b.id && a.type === b.type && a.checked === b.checked &&
    a.attachmentId === b.attachmentId && sameRuns(a.runs, b.runs)
}

function sameRuns(a: Run[], b: Run[]): boolean {
  return a.length === b.length && a.every((r: Run, i: number) =>
    r.bold === b[i].bold && r.text === b[i].text && r.size === b[i].size)
}

export function sameBlocks(a: Note, b: Note): boolean {
  return a.blocks.length === b.blocks.length && a.blocks.every((v: Block, i: number) => sameBlock(v, b.blocks[i]))
}

export function sameContent(a: Note, b: Note): boolean {
  return a.folder === b.folder && a.deleted === b.deleted && a.pinned === b.pinned && sameBlocks(a, b)
}

function byId(note: Note): Map<string, Block> {
  const result = new Map<string, Block>()
  note.blocks.forEach((b: Block) => { result.set(b.id, b) })
  return result
}

function sameOrder(a: Note, b: Note): boolean {
  return a.blocks.length === b.blocks.length && a.blocks.every((v: Block, i: number) => v.id === b.blocks[i].id)
}

// Reapply edits made while a request was in flight. Two incompatible changes
// produce a visible copy instead of silently flattening someone else's edits.
export function rebase(base: Note, local: Note, remote: Note): Note | undefined {
  if (sameContent(base, local)) {
    return remote
  }
  const next: Note = {
    id: local.id, rev: remote.rev, updatedAt: local.updatedAt, folder: local.folder,
    deleted: local.deleted, pinned: local.pinned, blocks: local.blocks
  }
  if (sameContent(base, remote)) {
    return next
  }
  if (local.deleted !== remote.deleted ||
    (local.folder !== remote.folder && local.folder !== base.folder && remote.folder !== base.folder)) {
    return undefined
  }
  if (local.folder === base.folder) {
    next.folder = remote.folder
  }
  if (local.pinned === base.pinned) {
    next.pinned = remote.pinned
  }
  if (!sameOrder(base, local) && !sameOrder(base, remote) && !sameOrder(local, remote)) {
    return undefined
  }
  const order = sameOrder(base, local) ? remote : local
  const old = byId(base)
  const a = byId(local)
  const b = byId(remote)
  for (const block of base.blocks) {
    const l = a.get(block.id)
    const r = b.get(block.id)
    if ((!l && r && !sameBlock(block, r)) || (!r && l && !sameBlock(block, l))) {
      return undefined
    }
  }
  next.blocks = []
  for (const block of order.blocks) {
    const before = old.get(block.id)
    const left = a.get(block.id)
    const right = b.get(block.id)
    if (!before) {
      if (left && right && !sameBlock(left, right)) {
        return undefined
      }
      next.blocks.push(block)
    } else if (!left || !right) {
      return undefined
    } else if (sameBlock(left, before)) {
      next.blocks.push(right)
    } else if (sameBlock(right, before) || sameBlock(left, right)) {
      next.blocks.push(left)
    } else {
      if (left.type !== right.type || left.type !== before.type || left.type === 'image' ||
        (!sameRuns(left.runs, before.runs) && !sameRuns(right.runs, before.runs) &&
          !sameRuns(left.runs, right.runs))) {
        return undefined
      }
      next.blocks.push({
        id: block.id, type: left.type, checked: left.checked === before.checked ? right.checked : left.checked,
        runs: sameRuns(left.runs, before.runs) ? right.runs : left.runs
      })
    }
  }
  return next
}

export function conflictCopy(note: Note, existing?: Note): Note {
  const fork = copyNote(note)
  fork.id = existing?.id ?? uuid()
  fork.updatedAt = Date.now()
  fork.rev = 0
  fork.deleted = false
  if (fork.blocks[0].type === 'image' && fork.blocks.length < MAX_BLOCKS) {
    const title = makeBlock('title', '冲突副本')
    if (existing && !fork.blocks.some((b: Block) => b.id === existing.blocks[0].id)) {
      title.id = existing.blocks[0].id
    }
    fork.blocks.unshift(title)
  } else {
    // Never make a valid document unsyncable just to add a marker. For a
    // full image-only note the new ID and local conflict notice distinguish it.
    const text = fork.blocks.find((b: Block) => b.type !== 'image')
    if (text) {
      if (text.runs.length >= MAX_RUNS) text.runs[0].text = '冲突副本 · ' + text.runs[0].text
      else text.runs.unshift({ text: '冲突副本 · ', size: 'm', bold: false })
    }
  }
  // The conflict redirect and new ID still identify a copy when its
  // original contents leave no space for the optional title.
  if (!fitsNoteBudget(JSON.stringify(fork))) fork.blocks = copyNote(note).blocks
  return fork
}

export function destructive(before: Note, after: Note): boolean {
  if (!before.deleted && after.deleted) {
    return true
  }
  const now = byId(after)
  for (const block of before.blocks) {
    const next = now.get(block.id)
    if (block.attachmentId && block.attachmentId !== next?.attachmentId) {
      return true
    }
    const a = block.runs.map((r: Run) => r.text).join('')
    const b = next ? next.runs.map((r: Run) => r.text).join('') : ''
    if (!a || a === b) {
      continue
    }
    if (!b) {
      return true
    }
    let start = 0
    let end = 0
    while (start < a.length && a[start] === b[start]) {
      start++
    }
    while (end < Math.min(a.length, b.length) - start && a[a.length - 1 - end] === b[b.length - 1 - end]) {
      end++
    }
    if (a.length - start - end >= 2) {
      return true
    }
  }
  return false
}
