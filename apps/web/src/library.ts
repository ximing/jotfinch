import { lines, text, type Block, type Note } from './model'

export type Entry = { note: Note; task?: Block; label?: string }
export const pageSize = 48

// Same sum over UTF-8 bytes as HarmonyOS Library.tint and the Mac Folder model.
const colors = ['#6459ed', '#3abfa9', '#59b65a', '#ed6347', '#a954d7', '#e8b807']
const utf8 = new TextEncoder()
export function folderTint(name: string) {
  if (!name) return colors[5]
  return colors[utf8.encode(name).reduce((sum, byte) => sum + byte, 0) % colors.length]
}

export function library(notes: Iterable<Note>, folders: Iterable<string>, scope: string, query: string, tasks: boolean) {
  const counts = new Map<string, number>([['', 0]])
  for (const name of folders) counts.set(name, 0)
  const term = query.toLowerCase().trim()
  const found = (value: string) => value.toLowerCase().includes(term)
  const rows: Entry[] = []
  let live = 0, trash = 0, pinned = 0, remaining = 0
  for (const note of notes) {
    if (note.deleted) trash++
    else {
      live++
      if (note.pinned) pinned++
      counts.set(note.folder, (counts.get(note.folder) || 0) + 1)
    }
    if (note.deleted !== (scope === 'trash') || (scope === 'pinned' && !note.pinned) ||
        (scope.startsWith('f:') && note.folder !== scope.slice(2))) continue
    const any = !term || found(note.folder)
    if (tasks && !note.deleted) {
      const matchTitle = any || found(lines(note)[0] || '')
      for (const task of note.blocks) {
        if (task.type !== 'check') continue
        const label = text(task).trim()
        if (!label || (!matchTitle && !found(label))) continue
        rows.push({ note, task, label })
        if (!task.checked) remaining++
      }
    } else if (any || lines(note).some(found)) rows.push({ note })
  }
  rows.sort((a, b) => Number(!!a.task?.checked) - Number(!!b.task?.checked) ||
    Number(b.note.pinned) - Number(a.note.pinned) || b.note.updatedAt - a.note.updatedAt)
  return { rows, counts, live, pinned, trash, remaining }
}

// Resolve by stable id. A list row may predate an incoming edit or a move.
export function toggleTask(note: Note, id: string, checked: boolean): Note | undefined {
  if (note.deleted) return
  const index = note.blocks.findIndex(b => b.type === 'check' && b.id === id)
  if (index < 0 || note.blocks[index].checked === checked) return
  const blocks = note.blocks.slice()
  blocks[index] = { ...blocks[index], checked }
  return { ...note, blocks }
}
