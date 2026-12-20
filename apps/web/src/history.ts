import { text, type Block, type Note } from './model'

export type Snapshot = { note: Note; at: number }
export const keepVersions = 20
function equalBlock(a: Block, b: Block) {
  return (
    a === b ||
    (a.id === b.id &&
      a.type === b.type &&
      a.checked === b.checked &&
      a.attachmentId === b.attachmentId &&
      a.runs.length === b.runs.length &&
      a.runs.every(
        (r, i) => r.text === b.runs[i].text && r.bold === b.runs[i].bold && r.size === b.runs[i].size,
      ))
  )
}

function destructiveChange(before: Note, after: Note) {
  const byId = new Map(after.blocks.map((block) => [block.id, block]))
  return before.blocks.some((old) => {
    const next = byId.get(old.id)
    if (old.attachmentId !== next?.attachmentId) return true
    if (next && equalBlock(old, next)) return false
    const a = text(old)
    if (!a) return false
    const b = next ? text(next) : ''
    if (!b) return true
    if (b.startsWith(a)) return false
    let start = 0,
      end = 0
    while (start < a.length && a[start] === b[start]) start++
    while (end < Math.min(a.length, b.length) - start && a[a.length - 1 - end] === b[b.length - 1 - end])
      end++
    const lost = a.length - start - end
    return lost >= 40 || (lost >= 3 && lost * 3 >= a.length) || (lost === a.length && !b.includes(a))
  })
}

// A session starts over after opening a different note. Coalescing uses the
// last saved version's timestamp, not the most recent individual keystroke.
export class Versions {
  private readonly last = new Map<string, number>()
  leave(id: string) {
    this.last.delete(id)
  }

  capture(previous: Note | undefined, next: Note, force = false, at = Date.now()): Snapshot | undefined {
    if (!previous || previous.id !== next.id) return
    const structural =
      previous.deleted !== next.deleted || previous.folder !== next.folder || previous.pinned !== next.pinned
    if (!force && !structural) {
      if (
        previous === next ||
        (previous.blocks.length === next.blocks.length &&
          previous.blocks.every((b, i) => equalBlock(b, next.blocks[i])))
      )
        return
      const saved = this.last.get(next.id)
      if (saved !== undefined && at >= saved && at - saved < 60000 && !destructiveChange(previous, next))
        return
    }
    this.last.set(next.id, at)
    return { note: previous, at }
  }
}
