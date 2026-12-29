import { isDeepStrictEqual as same } from 'node:util'
import { z } from 'zod'

export const id = z.string().regex(/^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/)
export const integer = z.number().int().min(0).max(Number.MAX_SAFE_INTEGER)
const run = z
  .object({
    text: z.string().refine((s) => !/[\r\n\0]/.test(s) && s.isWellFormed()),
    bold: z.boolean(),
    size: z.enum(['s', 'm', 'l']),
  })
  .strict()
const block = z
  .object({
    id,
    type: z.enum(['text', 'title', 'heading', 'bullet', 'ordered', 'check', 'image']),
    checked: z.boolean(),
    runs: z.array(run).max(10000),
    attachmentId: id.optional(),
  })
  .strict()
  .refine((b) => b.type !== 'image' || !!b.attachmentId)
export const note = z
  .object({
    id,
    rev: integer,
    updatedAt: integer,
    folder: z
      .string()
      .max(1024)
      .refine((s) => !s.includes('\0') && s.isWellFormed()),
    pinned: z.boolean(),
    deleted: z.boolean(),
    blocks: z.array(block).min(1).max(20000),
  })
  .strict()
  .refine((n) => new Set(n.blocks.map((b) => b.id)).size === n.blocks.length)
export const request = z
  .object({ opId: id, note, base: note.optional() })
  .strict()
  .refine((r) => !r.base || (r.base.id === r.note.id && r.base.rev === r.note.rev))

export type Note = z.infer<typeof note>
type Block = z.infer<typeof block>
export type Operation = z.infer<typeof request>
export type Outcome = { note: Note; error?: 'conflict' }

export class ApiError extends Error {
  constructor(
    readonly status: number,
    key: string,
  ) {
    super(key)
  }
}

const conflict = Symbol('conflict')

function field<T>(base: T, left: T, right: T): T {
  if (same(left, right) || same(right, base)) return left
  if (same(left, base)) return right
  throw conflict
}

function mergeBlock(base?: Block, left?: Block, right?: Block): Block | undefined {
  if (!base || !left || !right) return field(base, left, right)
  const type = field(base.type, left.type, right.type)
  const checked = field(base.checked, left.checked, right.checked)
  const attachmentId = field(base.attachmentId, left.attachmentId, right.attachmentId)
  const runs = field(base.runs, left.runs, right.runs)
  if (
    (type !== 'check' && checked !== base.checked) ||
    (type !== 'image' && attachmentId !== base.attachmentId)
  )
    throw conflict
  return { id: base.id, type, checked, runs, ...(attachmentId ? { attachmentId } : {}) }
}

// Each side's order of surviving blocks is a constraint. When two inserts
// have the same anchor, resolve their order deterministically by block ID.
function order(left: Block[], right: Block[], surviving: Map<string, Block>): Block[] {
  const a = left.filter((b) => surviving.has(b.id)).map((b) => b.id)
  const b = right.filter((b) => surviving.has(b.id)).map((b) => b.id)
  const inA = new Set(a),
    inB = new Set(b)
  let i = 0,
    j = 0
  const result: Block[] = []
  while (i < a.length || j < b.length) {
    const x = a[i],
      y = b[j]
    if (x && x === y) {
      result.push(surviving.get(x)!)
      i++
      j++
    } else if (x && !inB.has(x) && (!y || inA.has(y) || x < y)) {
      result.push(surviving.get(x)!)
      i++
    } else if (y && !inA.has(y)) {
      result.push(surviving.get(y)!)
      j++
    } else throw conflict // competing moves are ambiguous
  }
  return result
}

function index(n: Note) {
  return new Map(n.blocks.map((b) => [b.id, b]))
}
function merge(base: Note, left: Note, right: Note): Note {
  if (left.deleted !== right.deleted) throw conflict
  const a = index(left),
    b = index(right),
    old = index(base)
  const blocks = new Map<string, Block>()
  for (const key of new Set([...a.keys(), ...b.keys()])) {
    const value = mergeBlock(old.get(key), a.get(key), b.get(key))
    if (value) blocks.set(key, value)
  }
  if (!blocks.size || blocks.size > 20000) throw conflict
  return {
    ...right,
    pinned: field(base.pinned, left.pinned, right.pinned),
    folder: field(base.folder, left.folder, right.folder),
    blocks: order(left.blocks, right.blocks, blocks),
  }
}

export const maxNoteBytes = 4 * 1024 * 1024

export function resolve(op: Operation, current?: Note): Outcome {
  const { note: local, base } = op
  if (!current && local.rev !== 0) throw new ApiError(422, 'unknown_note')
  let value = local
  if (current && local.rev !== current.rev) {
    if (!base || !local.rev || local.rev > current.rev) return { note: current, error: 'conflict' }
    try {
      value = merge(base, local, current)
    } catch (err) {
      if (err !== conflict) throw err
      return { note: current, error: 'conflict' }
    }
  }
  const saved = { ...value, rev: (current?.rev ?? 0) + 1, updatedAt: Date.now() }
  // A valid pair of edits can combine into an oversized document. Leave
  // that pair unmerged so the caller can preserve the second version.
  if (Buffer.byteLength(JSON.stringify(saved)) > maxNoteBytes) {
    if (current && value !== local) return { note: current, error: 'conflict' }
    throw new ApiError(413, 'note_too_large')
  }
  return { note: saved }
}
