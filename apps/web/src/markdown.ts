import { archive } from './archive'
import { attachmentName, original } from './images'
import { type Note, type Run, title } from './model'

export function filename(raw: string) {
  const clean = raw.replace(/[\u0000-\u001f/\\:*?"<>|\u007f]/g, '-')
  const name = Array.from(clean)
    .slice(0, 48)
    .join('')
    .replace(/^[.\s]+|[.\s]+$/g, '')
  return name || '备忘'
}

function span(run: Run) {
  let value = run.text.replace(/([\\*_\[\]#<>~])/g, '\\$1')
  if (run.bold && value.trim()) value = value.replace(/^(\s*)(.*?)(\s*)$/s, '$1**$2**$3')
  if (run.size === 's') return '<small>' + value + '</small>'
  if (run.size === 'l') return '<big>' + value + '</big>'
  return value
}

export function markdown(note: Note, images: Map<string, string>) {
  let out = '',
    counter = 0,
    previousList = false
  for (const block of note.blocks) {
    const list = ['check', 'ordered', 'bullet'].includes(block.type)
    if (out && !(list && previousList)) out += '\n'
    previousList = list
    if (block.type !== 'ordered') counter = 0
    switch (block.type) {
      case 'title':
        out += '# '
        break
      case 'heading':
        out += '## '
        break
      case 'bullet':
        out += '- '
        break
      case 'ordered':
        out += ++counter + '. '
        break
      case 'check':
        out += block.checked ? '- [x] ' : '- [ ] '
        break
      case 'image': {
        const path = block.attachmentId && images.get(block.attachmentId)
        if (!path) throw Error('未找到原图。')
        out += '![图片](' + path + ')'
        break
      }
    }
    out += block.runs.map(span).join('') + '\n'
  }
  return out
}

export async function exportNotes(notes: Note[], read: (id: string) => Promise<Blob>) {
  if (!notes.length) throw Error('没有可以导出的备忘录。')
  const files = new Map<string, Blob>()
  const images = new Map<string, string>()
  const base = notes.length === 1 ? filename(title(notes[0])) : 'Jotfinch 备忘录'
  for (const [i, note] of notes.entries()) {
    for (const block of note.blocks) {
      if (block.type !== 'image') continue
      const id = block.attachmentId
      if (!id || !/^[a-f\d]{8}-(?:[a-f\d]{4}-){3}[a-f\d]{12}$/i.test(id))
        throw Error('图片标识无效，无法导出。')
      if (images.has(id)) continue
      try {
        const file = await original(await read(id))
        const path = 'images/' + attachmentName(id, file.type)
        images.set(id, path)
        files.set(path, file)
      } catch {
        throw Error('有原图尚未下载或无法读取。请联网加载图片后再导出。')
      }
    }
    const name = (notes.length > 1 ? i + 1 + '-' : '') + filename(title(note)) + '.md'
    const doc = new Blob([markdown(note, images)], { type: 'text/markdown;charset=utf-8' })
    if (!images.size && notes.length === 1) return { name, body: doc }
    files.set(name, doc)
  }
  return { name: base + '.zip', body: await archive(files) }
}
