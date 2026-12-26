import { isId } from './Model'

export interface EditorPosition {
  id: string
  start: number
  end: number
  scroll: number
}

export interface Workspace {
  section: string
  folder: string
  tasks: boolean
  query: string
  drawer: boolean
  selecting: boolean
  selected: string[]
  first: number
  top: number
  editor?: EditorPosition
}

function offset(n: number): number {
  return Number.isSafeInteger(n) && n >= 0 ? n : 0
}

// The account is implicit in the Journal namespace. Never serialize a document,
// a share draft or a picker URI into navigation state.
export function readWorkspace(json: string): Workspace | undefined {
  if (!json) return undefined
  try {
    const saved = JSON.parse(json) as Workspace
    const section = ['all', 'pinned', 'folder', 'trash'].includes(saved.section) ? saved.section : 'all'
    const tasks = section !== 'trash' && saved.tasks === true
    const selecting = !tasks && section !== 'trash' && saved.selecting === true
    const result: Workspace = {
      section: section,
      folder: section === 'folder' && typeof saved.folder === 'string' ? saved.folder : '',
      tasks: tasks, query: typeof saved.query === 'string' ? saved.query : '',
      drawer: saved.drawer === true, selecting: selecting,
      selected: selecting && Array.isArray(saved.selected) ?
        Array.from(new Set<string>(saved.selected.filter((id: string) => isId(id)))) : [],
      first: offset(saved.first),
      top: Number.isFinite(saved.top) && Math.abs(saved.top) < 10000 ? saved.top : 0
    }
    const editor = saved.editor
    if (editor && isId(editor.id)) {
      const start = offset(editor.start)
      result.editor = {
        id: editor.id, start: start, end: Math.max(start, offset(editor.end)),
        scroll: Number.isFinite(editor.scroll) ? Math.max(0, editor.scroll) : 0
      }
    }
    return result
  } catch (_) {
    return undefined
  }
}
