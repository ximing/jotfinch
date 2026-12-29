import { Decoration, DecorationSet } from 'prosemirror-view'
import type { Node as PNode } from 'prosemirror-model'

function literal(query: string) {
  return new RegExp(query.replace(/[.*+?^$(){}|[\]\\]/g, '\\$&'), 'giu')
}

export function snippet(lines: string[], query: string) {
  if (!query) return lines[0]
  const regex = literal(query)
  for (const line of lines) {
    const hit = regex.exec(line)
    if (!hit) continue
    const before = Array.from(line.slice(Math.max(0, hit.index - 12), hit.index)).slice(-6).join('')
    const after = Array.from(line.slice(hit.index + hit[0].length, hit.index + hit[0].length + 80)).join('')
    return (hit.index > before.length ? '…' : '') + before + hit[0] + after
  }
  return lines[0]
}

export function highlight(element: HTMLElement, value: string, query: string) {
  if (!query) {
    element.textContent = value
    return
  }
  let start = 0
  for (const hit of value.matchAll(literal(query))) {
    const marker = document.createElement('mark')
    marker.textContent = hit[0]
    element.append(value.slice(start, hit.index))
    start = hit.index + hit[0].length
    element.append(marker)
    if (start > 256) break
  }
  element.append(value.slice(start))
}

// ProseMirror decorations are ephemeral, so searching never changes undo
// history, splits stored runs or queues an edit. Positions use UTF-16 offsets.
export function matches(doc: PNode, query: string) {
  if (!query) return DecorationSet.empty
  const regex = literal(query)
  const found: Decoration[] = []
  doc.forEach((node, offset) => {
    if (found.length >= 2000) return
    if (node.type.name === 'picture') {
      if ('图片'.includes(query)) found.push(Decoration.node(offset, offset + 1, { class: 'hit' }))
      return
    }
    for (const hit of node.textContent.matchAll(regex)) {
      const start = offset + 1 + hit.index
      found.push(Decoration.inline(start, start + hit[0].length, { class: 'hit' }))
      if (found.length >= 2000) break
    }
  })
  return DecorationSet.create(doc, found)
}
