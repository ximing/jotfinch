type DropHandlers = {
  selected: (id: string) => string[]
  insert: (files: File[], event: DragEvent) => void
  create: (files: File[], folder?: string) => void
  move: (ids: string[], folder: string) => void
  disabled: () => boolean
}

// Keep dragged note IDs in memory. Arbitrary text dragged from another
// origin, tab or account cannot be used to move a local note.
export function enableDrop(handlers: DropHandlers) {
  const marker = 'application/x-jotfinch-selection'
  let ids: string[] = []
  let active: HTMLElement | null = null
  function hover(element: HTMLElement | null) {
    if (element === active) return
    active?.classList.remove('drop-target')
    active = element
    active?.classList.add('drop-target')
  }
  function clear() {
    ids = []
    hover(null)
  }
  document.addEventListener('dragstart', (event) => {
    clear()
    if (handlers.disabled()) return
    const row = (event.target as Element).closest<HTMLElement>('[data-note]')
    if (!row || !row.draggable || !event.dataTransfer) return
    ids = handlers.selected(row.dataset.note!)
    event.dataTransfer.setData(marker, 'move')
    event.dataTransfer.effectAllowed = 'move'
  })
  document.addEventListener('dragend', clear)
  document.addEventListener('dragleave', (event) => {
    if (!event.relatedTarget || !active?.contains(event.relatedTarget as Node)) hover(null)
  })
  function handle(event: DragEvent) {
    const transfer = event.dataTransfer
    if (!transfer) return
    const moving = ids.length > 0 && transfer.types.includes(marker)
    if (!moving && !transfer.types.includes('Files') && !transfer.files.length) return
    event.preventDefault()
    event.stopPropagation()
    const target = (event.target as Element).closest<HTMLElement>(
      moving ? '[data-folder]' : '#list, #page, [data-folder]',
    )
    if (handlers.disabled() || !target || target.hidden || target.dataset.disabled === 'true') {
      transfer.dropEffect = 'none'
      hover(null)
      return
    }
    transfer.dropEffect = moving ? 'move' : 'copy'
    if (event.type === 'dragover') {
      hover(target)
      return
    }
    const selected = ids
    clear()
    if (moving) handlers.move(selected, target.dataset.folder!)
    else {
      const files = Array.from(transfer.files)
      if (!files.length) return
      if (target.id === 'page') handlers.insert(files, event)
      else handlers.create(files, target.dataset.folder)
    }
  }
  // Capture before ProseMirror interprets a browser file drop as rich text.
  document.addEventListener('dragover', handle, true)
  document.addEventListener('drop', handle, true)
}
