import { KeyCode } from '@kit.InputKit'
import { Block, makeBlock, Note, Run } from '../data/Model'

export interface Point {
  row: number
  col: number
}

export function textOf(block: Block): string {
  return block.type === 'image' ? '\uFFFC' : block.runs.map((r: Run) => r.text).join('')
}

export function isList(kind: string): boolean {
  return kind === 'ordered' || kind === 'bullet' || kind === 'check'
}

export function withBlocks(note: Note, blocks: Block[]): Note {
  return { id: note.id, rev: note.rev, updatedAt: Date.now(), folder: note.folder,
    pinned: note.pinned, deleted: note.deleted, blocks: blocks }
}

export function withStyle(run: Run, text: string): Run {
  return { text: text, size: run.size, bold: run.bold }
}

function line(base: Block, runs: Run[]): Block {
  const compact: Run[] = []
  runs.forEach((run: Run) => {
    if (!run.text) return
    const prev = compact[compact.length - 1]
    if (prev && prev.bold === run.bold && prev.size === run.size) {
      compact[compact.length - 1] = withStyle(prev, prev.text + run.text)
    } else {
      compact.push(run)
    }
  })
  return { id: base.id, type: base.type, checked: base.checked, runs: compact }
}

function slice(runs: Run[], from: number, to: number): Run[] {
  const result: Run[] = []
  let start = 0
  for (const run of runs) {
    if (start >= to) break
    const end = start + run.text.length
    if (end > from) {
      result.push(withStyle(run, run.text.slice(Math.max(from - start, 0), to - start)))
    }
    start = end
  }
  return result
}

export function styleAt(block: Block, col: number): Run {
  const i = Math.max(0, col - 1)
  const r = slice(block.runs, i, i + 1)
  return r.length > 0 ? withStyle(r[0], '') : { text: '', size: 'm', bold: false }
}

export function format(blocks: Block[], a: Point, b: Point, bold: boolean, size: string): Block[] {
  return blocks.map((block: Block, i: number): Block => {
    if (i < a.row || i > b.row || block.type === 'image') return block
    const n = textOf(block).length
    const start = i === a.row ? a.col : 0
    const end = i === b.row ? b.col : n
    if (end <= start) return block
    const middle = slice(block.runs, start, end).map((r: Run): Run => {
      return { text: r.text, size: size || r.size, bold: size ? r.bold : bold }
    })
    return line(block, slice(block.runs, 0, start).concat(middle, slice(block.runs, end, n)))
  })
}

export function kind(blocks: Block[], from: number, to: number, type: string): Block[] {
  const toggle = blocks.slice(from, to + 1).every((b: Block) => b.type === type)
  return blocks.map((block: Block, i: number): Block => {
    if (i < from || i > to || block.type === 'image') return block
    return { id: block.id, type: toggle ? 'text' : type, checked: false, runs: block.runs }
  })
}

// RichEditor counts UTF-16 code units, including our display-only list prefixes and one unit per image.
export class Positions {
  labels: string[] = []
  starts: number[] = []
  ends: number[] = []

  constructor(blocks: Block[]) {
    let n = 0
    let index = 0
    for (const block of blocks) {
      let label = ''
      if (block.type === 'ordered') label = (++index).toString() + '.  '
      else index = 0
      if (block.type === 'check') label = block.checked ? '◉  ' : '○  '
      if (block.type === 'bullet') label = '•  '
      this.labels.push(label)
      this.starts.push(n + label.length)
      n += label.length + textOf(block).length
      this.ends.push(n)
      n++
    }
  }

  // An inline edit changes the offsets after this row, never the list
  // labels. Appending at the end of a long document stays constant-time.
  shift(row: number, delta: number): void {
    if (!delta) return
    this.ends[row] += delta
    for (let i = row + 1; i < this.ends.length; i++) {
      this.starts[i] += delta
      this.ends[i] += delta
    }
  }

  at(offset: number): Point {
    let row = 0
    let hi = this.ends.length - 1
    while (row < hi) {
      const mid = Math.floor((row + hi) / 2)
      if (offset > this.ends[mid]) row = mid + 1
      else hi = mid
    }
    return { row: row, col: Math.max(0, Math.min(offset, this.ends[row]) - this.starts[row]) }
  }

  offset(point: Point): number {
    const row = Math.min(point.row, this.starts.length - 1)
    return Math.min(this.ends[row], this.starts[row] + point.col)
  }
}

// Select a stable window of image paragraphs. Keep two images above
// the viewport for small reverse scrolls and prefetch below it.
export function imageWindow(rows: number[], top: number, limit: number): number[] {
  if (rows.length <= limit) return rows
  let lo = 0
  let hi = rows.length
  while (lo < hi) {
    const mid = Math.floor((lo + hi) / 2)
    if (rows[mid] < top) lo = mid + 1
    else hi = mid
  }
  const start = Math.min(rows.length - limit, Math.max(0, lo - 2))
  return rows.slice(start, start + limit)
}

export interface Edit {
  blocks: Block[]
  caret: Point
}

// The surviving text keeps its original block ID. Never merge an image and text into one paragraph.
export function replace(blocks: Block[], a: Point, b: Point, value: string, style: Run): Edit {
  const left = blocks.slice(0, a.row)
  const right = blocks.slice(b.row + 1)
  const first = blocks[a.row]
  const last = blocks[b.row]
  if (first === last && isList(first.type) && !textOf(first) && value === '\n') {
    return { blocks: kind(blocks, a.row, a.row, 'text'), caret: a }
  }

  const prefix = slice(first.runs, 0, a.col)
  const suffix = slice(last.runs, b.col, textOf(last).length)
  const keepLeft = first.type === 'image' && a.col > 0
  const keepRight = last.type === 'image' && b.col === 0
  let input = value.replace(/[\r\u0000\uFFFC]/g, '')
  if (keepLeft) {
    left.push(first)
    if (input.startsWith('\n')) input = input.slice(1)
  }
  if (keepRight) {
    right.unshift(last)
    if (input.endsWith('\n')) input = input.slice(0, -1)
  }
  if ((keepLeft || keepRight) && !input && value !== '\n' && !prefix.length && !suffix.length) {
    return { blocks: left.concat(right), caret: a }
  }

  const preserveLast = a.col === 0 && a.row !== b.row && b.col === 0 && last.type !== 'image'
  const head = first.type !== 'image' && !preserveLast ? first : last.type !== 'image' ? last : makeBlock()
  const parts = input.split('\n')
  const insert = parts.map((part: string, i: number): Block => {
    const tail = i === parts.length - 1
    const base = i === 0 ? head :
      (tail && head !== last && last.type !== 'image' ? last : makeBlock(isList(head.type) ? head.type : 'text'))
    const runs: Run[] = i === 0 ? prefix.slice() : []
    if (part) runs.push(withStyle(style, part))
    return line(base, tail ? runs.concat(suffix) : runs)
  })
  const end = insert[insert.length - 1]
  return { blocks: left.concat(insert, right), caret: {
    row: left.length + insert.length - 1, col: textOf(end).length - (last.type === 'image' ? 0 : textOf(last).length - b.col)
  } }
}

export function insertPhotos(blocks: Block[], row: number, pictures: Block[]): Edit {
  const i = textOf(blocks[row]) ? row + 1 : row
  const middle = pictures.concat([makeBlock()])
  return { blocks: blocks.slice(0, i).concat(middle, blocks.slice(row + 1)), caret: { row: i + pictures.length, col: 0 } }
}

export function sharedBlocks(fresh: boolean, text: string, pictures: Block[]): Block[] {
  const result: Block[] = []
  if (text.trim()) {
    text.replace(/\r\n?/g, '\n').replace(/[\u0000\uFFFC]/g, '').split('\n').forEach((part: string, index: number) => {
      result.push(makeBlock(fresh && index === 0 ? 'title' : 'text', part))
    })
  }
  if (pictures.length) return result.concat(pictures, [makeBlock()])
  if (result.length === 0) throw new Error('没有可保存的内容')
  return result
}

function escapeRun(run: Run): string {
  const raw = run.text.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/[\\`*_{}\[\]()#+.!|>~-]/g, '\\$&')
  const core = raw.trim()
  let text = raw
  if (run.bold && core.length) {
    const i = raw.indexOf(core)
    text = raw.slice(0, i) + '**' + core + '**' + raw.slice(i + core.length)
  }
  if (run.size === 's') return '<small>' + text + '</small>'
  if (run.size === 'l') return '<big>' + text + '</big>'
  return text
}

export function markdown(note: Note, images: Map<string, string>): string {
  let index = 0
  return note.blocks.map((block: Block): string => {
    if (block.type !== 'ordered') index = 0
    const body = block.runs.map((run: Run) => escapeRun(run)).join('')
    switch (block.type) {
      case 'title': return '# ' + body
      case 'heading': return '## ' + body
      case 'bullet': return '- ' + body
      case 'ordered': return (++index).toString() + '. ' + body
      case 'check': return (block.checked ? '- [x] ' : '- [ ] ') + body
      case 'image': {
        const path = images.get(block.attachmentId ?? '')
        if (!path) throw new Error('原图尚未下载完成')
        return '![图片](' + path + ')'
      }
      default: return body
    }
  }).join('\n\n') + '\n'
}

// Eight tools stay in view on a 280 vp split window. Below 272 vp keep
// a usable touch target and let the horizontal toolbar scroll.
export function toolWidth(width: number): number {
  return Math.min(48, Math.max(34, Math.floor(width / 8)))
}

export const MAX_HIGHLIGHTS = 250

export interface HighlightSegment {
  run: Run
  text: string
  highlight: boolean
}

export interface HighlightResult {
  segments: HighlightSegment[]
  remaining: number
}

export function highlightSegments(runs: Run[], search: string, remaining: number): HighlightResult {
  const needle = search.toLowerCase()
  const segments: HighlightSegment[] = []
  let left = Math.max(0, remaining)
  if (!needle || left <= 0) {
    for (const run of runs) {
      if (run.text) segments.push({ run: run, text: run.text, highlight: false })
    }
    return { segments: segments, remaining: left }
  }
  const raw = runs.map((r: Run) => r.text).join('')
  const lower = raw.toLowerCase()
  if (lower.length !== raw.length) {
    for (const run of runs) {
      if (run.text) segments.push({ run: run, text: run.text, highlight: false })
    }
    return { segments: segments, remaining: left }
  }
  let hit = lower.indexOf(needle)
  if (hit !== -1) left--
  let index = 0
  for (const run of runs) {
    const start = index
    const end = start + run.text.length
    while (index < end) {
      const match = hit !== -1 && index >= hit
      const next = hit === -1 ? end : Math.min(end, match ? hit + needle.length : hit)
      if (next > index) {
        segments.push({ run: run, text: run.text.slice(index - start, next - start), highlight: match })
      }
      index = next
      if (match && index >= hit + needle.length) {
        if (left > 0) {
          hit = lower.indexOf(needle, index)
          if (hit !== -1) left--
        } else {
          hit = -1
        }
      }
    }
  }
  return { segments: segments, remaining: left }
}

export interface PixelSize {
  width: number
  height: number
}

export function downsampleSize(width: number, height: number, maxSide: number): PixelSize {
  if (width <= 0 || height <= 0) return { width: 1, height: 1 }
  const limit = Math.max(1, maxSide)
  const scale = Math.min(1, limit / Math.max(width, height))
  return {
    width: Math.max(1, Math.round(width * scale)),
    height: Math.max(1, Math.round(height * scale))
  }
}

export interface ExifTransform {
  flipH: boolean
  flipV: boolean
  rotate: number
}

// EXIF Orientation values 1..8 (both HarmonyOS string names and numeric strings).
export function exifTransform(orientation: string): ExifTransform {
  switch (orientation.trim()) {
    case '2':
    case 'Top-right':
      return { flipH: true, flipV: false, rotate: 0 }
    case '3':
    case 'Bottom-right':
      return { flipH: false, flipV: false, rotate: 180 }
    case '4':
    case 'Bottom-left':
      return { flipH: false, flipV: true, rotate: 0 }
    case '5':
    case 'Left-top':
      return { flipH: true, flipV: false, rotate: 270 }
    case '6':
    case 'Right-top':
      return { flipH: false, flipV: false, rotate: 90 }
    case '7':
    case 'Right-bottom':
      return { flipH: true, flipV: false, rotate: 90 }
    case '8':
    case 'Left-bottom':
      return { flipH: false, flipV: false, rotate: 270 }
    default:
      return { flipH: false, flipV: false, rotate: 0 }
  }
}

// Handle a shortcut on key-down only, before RichEditor can also apply it
// to its own span-based undo stack. Leave AltGr and ordinary IME input alone.
export function editorCommand(event: KeyEvent): string {
  if (event.type !== KeyType.Down || !event.getModifierKeyState?.(['ctrl']) ||
    event.getModifierKeyState(['alt'])) return ''
  if (event.keyCode === KeyCode.KEYCODE_B) return 'bold'
  if (event.keyCode === KeyCode.KEYCODE_Z) return event.getModifierKeyState(['shift']) ? 'redo' : 'undo'
  if (event.keyCode === KeyCode.KEYCODE_ENTER || event.keyCode === KeyCode.KEYCODE_NUMPAD_ENTER) return 'check'
  return ''
}
