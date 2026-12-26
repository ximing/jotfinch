import { FolderItem } from '../data/LibraryIndex'

export interface Panes {
  side: number
  list: number
  gap: number
  stacked: boolean
  split: boolean
}

export function panes(width: number, height: number, x: number, dx: number, y: number, dy: number): Panes {
  // The fold is in local, safe-area coordinates. A keyboard, split screen or
  // floating window can leave only one usable side of a physical crease.
  if (y >= 210 && height - y - dy >= 240) {
    return { side: 0, list: y, gap: Math.max(1, dy), stacked: true, split: true }
  }
  if (x >= 280 && width - x - dx >= 320) {
    const side = x >= 530 ? Math.min(264, Math.floor(x * 0.41)) : 0
    return { side, list: x - side, gap: Math.max(1, dx), stacked: false, split: true }
  }
  const side = width >= 1040 ? Math.min(268, Math.floor(width * 0.21)) : 0
  const split = width >= 660
  const list = split ? Math.min(402, Math.max(296, Math.floor((width - side) * 0.4))) : width
  return { side, list, gap: split ? 1 : 0, stacked: false, split }
}

export function drawerWidth(width: number, hinge: number): number {
  return Math.min(410, width * 0.78, hinge >= 260 ? hinge : 410)
}

export function drawerTarget(distance: number, elapsed: number, progress: number): boolean {
  return Math.abs(distance) > 42 && elapsed < 350 ? distance > 0 : progress > 0.5
}

export interface DialogArea {
  width: number
  height: number
  offsetX: number
  offsetY: number
}

export function dialogArea(width: number, height: number, x: number, dx: number, y: number, dy: number): DialogArea {
  const area: DialogArea = { width, height, offsetX: 0, offsetY: 0 }
  if (x > 0 && x + dx < width) {
    const right = width - x - dx
    if (Math.max(x, right) >= 260) {
      area.width = Math.max(x, right)
      area.offsetX = x >= right ? (x - width) / 2 : (x + dx) / 2
    }
  }
  if (y > 0 && y + dy < height) {
    const bottom = height - y - dy
    if (Math.max(y, bottom) >= 210) {
      area.height = Math.max(y, bottom)
      area.offsetY = y >= bottom ? (y - height) / 2 : (y + dy) / 2
    }
  }
  return area
}

export function folderError(name: string, folders: FolderItem[]): string {
  if (!name.trim()) return '请输入文件夹名称'
  if (name.length > 60 || /[\x00-\x1f\x7f-\x9f]/.test(name)) return '请使用 60 个字符以内的单行名称'
  if (['默认', '全部备忘', '已置顶', '最近删除', '未分类'].includes(name)) return '这是系统保留的名称'
  return folders.some((item: FolderItem) => item.name.toLowerCase() === name.toLowerCase()) ? '该文件夹已存在' : ''
}

// Same sum of unsigned UTF-8 bytes and palette as the Android application.
const COLORS: string[] = ['#6459ED', '#3ABFA9', '#59B65A', '#ED6347', '#A954D7', '#E8B807']
export function tint(folder: string): string {
  if (!folder) return COLORS[5]
  let sum = 0
  for (const char of folder) {
    let code = char.codePointAt(0) ?? 0
    if (code < 128) {
      sum += code
      continue
    }
    const prefix = code < 2048 ? 192 : code < 65536 ? 224 : 240
    for (let bytes = prefix === 192 ? 1 : prefix === 224 ? 2 : 3; bytes > 0; bytes--) {
      sum += 128 + (code & 63)
      code >>= 6
    }
    sum += code + prefix
  }
  return COLORS[sum % COLORS.length]
}

function clockText(d: Date): string {
  return d.getHours().toString().padStart(2, '0') + ':' + d.getMinutes().toString().padStart(2, '0')
}

export function dateTime(ms: number): string {
  const d = new Date(ms)
  return d.getFullYear() + '年' + (d.getMonth() + 1) + '月' + d.getDate() + '日 ' + clockText(d)
}

export function savedTime(ms: number): string {
  const d = new Date(ms)
  return dateTime(ms) + ':' + d.getSeconds().toString().padStart(2, '0')
}

export function stamp(ms: number): string {
  const d = new Date(ms)
  const today = new Date()
  if (today.toDateString() === d.toDateString()) {
    return clockText(d)
  }
  const prefix = today.getFullYear() === d.getFullYear() ? '' : d.getFullYear().toString() + '年'
  return prefix + (d.getMonth() + 1).toString() + '月' + d.getDate().toString() + '日'
}

export interface Mark {
  text: string
  match: boolean
}
export function marked(text: string, query: string): Mark[] {
  const term = query.trim().toLowerCase()
  const lower = text.toLowerCase()
  const result: Mark[] = []
  let pos = 0
  if (term.length) {
    let i = lower.indexOf(term)
    while (i >= 0) {
      if (i > pos) result.push({ text: text.slice(pos, i), match: false })
      pos = i + term.length
      result.push({ text: text.slice(i, pos), match: true })
      i = lower.indexOf(term, pos)
    }
  }
  if (pos < text.length) result.push({ text: text.slice(pos), match: false })
  return result
}
