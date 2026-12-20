export type Size = 's' | 'm' | 'l'
export type Kind = 'text' | 'title' | 'heading' | 'check' | 'bullet' | 'ordered' | 'image'
export type Run = { text: string; bold: boolean; size: Size }
export type Block = { id: string; type: Kind; checked: boolean; runs: Run[]; attachmentId?: string }
export type Note = {
  id: string
  rev: number
  updatedAt: number
  folder: string
  pinned: boolean
  deleted: boolean
  blocks: Block[]
}
export type Request = { opId: string; note: Note; base?: Note }
export type Row = { note: Note; base?: Note; dirty: boolean; pending?: Request; rejected?: number }
export const uuid = () => crypto.randomUUID()
export function line(type: Kind = 'text', text = ''): Block {
  return { id: uuid(), type, checked: false, runs: text ? [{ text, bold: false, size: 'm' }] : [] }
}
export function newNote(folder = ''): Note {
  return {
    id: uuid(),
    rev: 0,
    updatedAt: Date.now(),
    folder,
    pinned: false,
    deleted: false,
    blocks: [line('title')],
  }
}
export const text = (b: Block) => b.runs.map((r) => r.text).join('')
export const lines = (n: Note) =>
  n.blocks.map((b) => (b.type === 'image' ? '图片' : text(b).trim())).filter(Boolean)
export const title = (n: Note) => lines(n)[0] || '新备忘录'
export const contents = (n: Note) => JSON.stringify([n.blocks, n.pinned, n.deleted, n.folder])
export function ready(note: Note): Row {
  return { note, base: note, dirty: false }
}
export function freeze(row: Row): Request {
  return row.pending ?? { opId: uuid(), note: row.note, ...(row.base ? { base: row.base } : {}) }
}

// Re-apply an edit typed after send. If both writers touched the same part,
// surface a copy instead of discarding the newer keystrokes.
function rebase(sent: Note, draft: Note, ack: Note): Note | undefined {
  const same = (a: unknown, b: unknown) => JSON.stringify(a) === JSON.stringify(b)
  function choose<T>(base: T, local: T, server: T): T {
    if (same(base, server) || same(local, server)) return local
    if (same(base, local)) return server
    throw new Error('overlap')
  }
  try {
    const pinned = choose(sent.pinned, draft.pinned, ack.pinned)
    const folder = choose(sent.folder, draft.folder, ack.folder)
    const deleted = choose(sent.deleted, draft.deleted, ack.deleted)
    const ids = (n: Note) => n.blocks.map((b) => b.id)
    const keys = choose(ids(sent), ids(draft), ids(ack))
    const byId = (n: Note) => new Map(n.blocks.map((b) => [b.id, b]))
    const a = byId(sent),
      b = byId(draft),
      c = byId(ack)
    for (const id of a.keys()) {
      if (!b.has(id) || !c.has(id)) choose(a.get(id), b.get(id), c.get(id))
    }
    const blocks = keys.map((id) => choose(a.get(id), b.get(id), c.get(id))!)
    return { ...draft, rev: ack.rev, folder, pinned, deleted, blocks }
  } catch {
    return undefined
  }
}
export function accept(row: Row, ack: Note, conflict: boolean): Row[] {
  const draft = row.note,
    sent = row.pending!.note
  if (!conflict) {
    if (contents(sent) === contents(draft)) return [ready(ack)]
    const result = rebase(sent, draft, ack)
    if (result) return [{ note: result, base: ack, dirty: true }]
  }
  const copy: Note = {
    ...draft,
    id: uuid(),
    rev: 0,
    updatedAt: Date.now(),
    deleted: false,
    blocks: [line('title', '冲突副本 · ' + title(draft)), ...draft.blocks],
  }
  return [ready(ack), { note: copy, dirty: true }]
}
