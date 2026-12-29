import { Schema, Fragment, Slice, type Node as PNode, type Mark } from 'prosemirror-model'
import { EditorState, NodeSelection, Plugin, TextSelection, type Command } from 'prosemirror-state'
import { EditorView, type NodeView } from 'prosemirror-view'
import { baseKeymap, toggleMark } from 'prosemirror-commands'
import { history, undo, redo } from 'prosemirror-history'
import { keymap } from 'prosemirror-keymap'
import { line, uuid, type Block, type Kind, type Size, type Run } from './model'

import { matches } from './search'
import { attachmentName, original, preview } from './images'
import type { StoredImage } from './db'

const schema = new Schema({
  nodes: {
    doc: { content: 'block+' },
    line: {
      group: 'block',
      content: 'text*',
      attrs: { id: { default: '' }, kind: { default: 'text' }, checked: { default: false } },
      parseDOM: [
        { tag: 'h1', attrs: { kind: 'title' } },
        { tag: 'h2', attrs: { kind: 'heading' } },
        {
          tag: 'li',
          getAttrs: (el) => ({ kind: el.parentElement?.tagName === 'OL' ? 'ordered' : 'bullet' }),
        },
        { tag: 'p' },
        { tag: 'div' },
      ],
      toDOM: (n) => ['p', { 'data-kind': n.attrs.kind }, 0],
    },
    picture: {
      group: 'block',
      atom: true,
      selectable: true,
      draggable: false,
      attrs: { id: { default: '' }, attachmentId: { default: '' } },
      toDOM: () => ['figure', '图片'],
    },
    text: { group: 'inline' },
  },
  marks: {
    strong: {
      parseDOM: [
        { tag: 'strong' },
        { tag: 'b' },
        { style: 'font-weight', getAttrs: (v) => (v === 'bold' || Number(v) >= 600 ? null : false) },
      ],
      toDOM: () => ['strong', 0],
    },
    size: {
      attrs: { v: {} },
      toDOM: (n) => ['span', { 'data-size': n.attrs.v }, 0],
      parseDOM: [
        { tag: 'span[data-size="s"]', attrs: { v: 's' } },
        { tag: 'span[data-size="l"]', attrs: { v: 'l' } },
      ],
    },
  },
})
export function toDoc(blocks: Block[]) {
  return schema.node(
    'doc',
    null,
    blocks.map((b) => {
      if (b.type === 'image') return schema.node('picture', { id: b.id, attachmentId: b.attachmentId })
      return schema.node(
        'line',
        { id: b.id, kind: b.type, checked: b.checked },
        b.runs.flatMap((r) => {
          if (!r.text) return []
          const marks: Mark[] = []
          if (r.bold) marks.push(schema.mark('strong'))
          if (r.size !== 'm') marks.push(schema.mark('size', { v: r.size }))
          return [schema.text(r.text, marks)]
        }),
      )
    }),
  )
}
export function fromDoc(doc: PNode) {
  const result: Block[] = []
  doc.forEach((n) => {
    if (n.type.name === 'picture') {
      result.push({
        type: 'image',
        id: n.attrs.id,
        checked: false,
        runs: [],
        attachmentId: n.attrs.attachmentId,
      })
      return
    }
    const runs: Run[] = []
    n.forEach((t) =>
      runs.push({
        text: t.textContent.replace(/[\n\r]/g, ' '),
        bold: !!schema.marks.strong.isInSet(t.marks),
        size: schema.marks.size.isInSet(t.marks)?.attrs.v ?? 'm',
      }),
    )
    result.push({ id: n.attrs.id, type: n.attrs.kind, checked: n.attrs.checked, runs })
  })
  return result
}

const uniqueIds = new Plugin({
  appendTransaction(txs, _, state) {
    if (!txs.some((t) => t.docChanged)) return
    const seen = new Set<string>(),
      tr = state.tr
    state.doc.forEach((n, pos) => {
      if (!n.attrs.id || seen.has(n.attrs.id)) tr.setNodeMarkup(pos, undefined, { ...n.attrs, id: uuid() })
      seen.add(n.attrs.id)
    })
    return tr.docChanged ? tr : undefined
  },
})

function lineView(node: PNode, view: EditorView, getPos: () => number | undefined): NodeView {
  const dom = document.createElement('div'),
    copy = document.createElement('div')
  const marker = document.createElement('span')
  marker.className = 'marker'
  marker.contentEditable = 'false'
  copy.className = 'copy'
  dom.className = 'line'
  dom.append(marker, copy)
  function refresh(n: PNode) {
    if (n.type !== node.type) return false
    dom.dataset.block = n.attrs.id
    dom.dataset.kind = n.attrs.kind
    dom.dataset.checked = String(n.attrs.checked)
    if (n.attrs.kind === 'check') {
      marker.setAttribute('role', 'checkbox')
      marker.setAttribute('aria-label', n.attrs.checked ? '取消完成' : '标记完成')
      marker.setAttribute('aria-checked', String(n.attrs.checked))
      marker.tabIndex = 0
    } else {
      marker.removeAttribute('role')
      marker.removeAttribute('aria-checked')
      marker.removeAttribute('aria-label')
      marker.removeAttribute('tabindex')
    }
    return true
  }
  function toggle() {
    const pos = getPos()
    if (pos === undefined || !view.editable) return
    const b = view.state.doc.nodeAt(pos)
    if (!b || b.attrs.kind !== 'check') return
    view.dispatch(view.state.tr.setNodeMarkup(pos, undefined, { ...b.attrs, checked: !b.attrs.checked }))
  }
  marker.onmousedown = (e) => e.preventDefault()
  marker.onclick = toggle
  marker.onkeydown = (e) => {
    if (e.key === 'Enter' || e.key === ' ') {
      e.preventDefault()
      toggle()
    }
  }
  refresh(node)
  return {
    dom,
    contentDOM: copy,
    update: refresh,
    stopEvent: (e) => e.target === marker,
    ignoreMutation: (m) => m.type !== 'selection' && !copy.contains(m.target),
  }
}

function pictureView(node: PNode, load: (id: string) => Promise<Blob>): NodeView {
  const dom = document.createElement('figure')
  dom.className = 'image picture'
  dom.dataset.attachment = node.attrs.attachmentId
  let active = true,
    url: string | undefined
  const loadImage = async () => {
    dom.textContent = '正在读取图片…'
    try {
      const id = node.attrs.attachmentId as string
      const blob = await original(await load(id))
      if (!active) return
      const img = new Image()
      url = URL.createObjectURL(blob)
      img.src = url
      img.alt = '图片'
      img.title = '双击或按空格预览 · 右键复制或保存原图'
      img.draggable = true
      img.ondragstart = (event) => {
        const data = event.dataTransfer
        if (!data || !url) return
        const name = attachmentName(id, blob.type)
        data.effectAllowed = 'copy'
        data.setData('DownloadURL', blob.type + ':' + name + ':' + url)
        data.setData('text/uri-list', url)
      }
      img.ondblclick = img.oncontextmenu = (event: MouseEvent) => {
        event.preventDefault()
        preview(id, blob)
      }
      dom.replaceChildren(img)
    } catch {
      const retry = document.createElement('button')
      retry.textContent = '图片暂不可用，点击重试'
      retry.onclick = () => void loadImage()
      dom.replaceChildren(retry)
    }
  }
  // Wait until the note and the new files have entered the same IDB transaction.
  queueMicrotask(() => {
    if (active) void loadImage()
  })
  return {
    dom,
    stopEvent: (event) => ['dragstart', 'dragend', 'dblclick', 'contextmenu'].includes(event.type),
    ignoreMutation: () => true,
    destroy() {
      active = false
      if (url) URL.revokeObjectURL(url)
    },
  }
}
const enter: Command = (state, send) => {
  const tr = state.tr.deleteSelection()
  const { $from } = tr.selection
  const n = $from.parent
  if (n.type.name !== 'line') return false
  if (n.content.size === 0 && ['check', 'bullet', 'ordered'].includes(n.attrs.kind)) {
    send?.(tr.setNodeMarkup($from.before(), undefined, { ...n.attrs, kind: 'text', checked: false }))
  } else {
    const kind = ['heading', 'title'].includes(n.attrs.kind) ? 'text' : n.attrs.kind
    send?.(
      tr
        .split($from.pos, 1, [{ type: n.type, attrs: { kind, id: uuid(), checked: false } }])
        .scrollIntoView(),
    )
  }
  return true
}

export function insertPictures(state: EditorState, ids: string[], position?: number) {
  const nodes = ids.map((id) => schema.node('picture', { id: uuid(), attachmentId: id }))
  const tr = state.tr
  if (position !== undefined) {
    const point = state.doc.resolve(Math.max(0, Math.min(position, state.doc.content.size)))
    // near() may select an entire picture at a block boundary. A file drop
    // never replaces content, even if another node or text was selected.
    if (!point.parent.isTextblock) {
      const offset = point.pos + (point.nodeAfter?.type.name === 'picture' ? point.nodeAfter.nodeSize : 0)
      if (offset === state.doc.content.size || state.doc.nodeAt(offset)?.type.name === 'picture')
        nodes.push(schema.node('line', { id: uuid() }))
      tr.insert(offset, nodes)
      return tr.setSelection(TextSelection.near(tr.doc.resolve(offset + ids.length)))
    }
    tr.setSelection(TextSelection.create(state.doc, point.pos))
  }
  const end = tr.selection.$to
  if (!end.parent.isTextblock || end.parentOffset === end.parent.content.size)
    nodes.push(schema.node('line', { id: uuid() }))
  return tr.replaceSelection(new Slice(Fragment.from(nodes), 0, 0))
}

export class Editor {
  readonly view: EditorView
  private loading = false
  constructor(
    root: HTMLElement,
    save: (blocks: Block[], images?: StoredImage[]) => void,
    composing: (v: boolean) => void,
    load: (id: string) => Promise<Blob>,
    addFiles: (files: File[]) => void,
  ) {
    this.view = new EditorView(root, {
      state: this.state([line('title')]),
      attributes: {
        role: 'textbox',
        'aria-label': '备忘录正文',
        'aria-multiline': 'true',
        spellcheck: 'false',
      },
      nodeViews: { line: lineView, picture: (n) => pictureView(n, load) },
      handleKeyDown(view, event) {
        const selection = view.state.selection
        if (
          event.key !== ' ' ||
          !(selection instanceof NodeSelection) ||
          selection.node.type.name !== 'picture'
        )
          return false
        const image = (view.nodeDOM(selection.from) as HTMLElement | null)?.querySelector('img')
        if (!image) return false
        image.dispatchEvent(new MouseEvent('dblclick', { cancelable: true }))
        return true
      },
      handleDOMEvents: {
        compositionstart: () => {
          composing(true)
          return false
        },
        compositionend: () => {
          queueMicrotask(() => composing(false))
          return false
        },
      },
      handlePaste(_, event) {
        const files = Array.from(event.clipboardData?.files ?? [])
        if (!files.length) return false
        addFiles(files)
        return true
      },
      clipboardTextParser(raw) {
        const blocks = raw
          .replace(/\r\n?/g, '\n')
          .split('\n')
          .map((s) => line('text', s))
        return Slice.maxOpen(Fragment.from(toDoc(blocks).content))
      },
      dispatchTransaction: (tr) => {
        const prior = this.view.state
        const next = prior.apply(tr)
        this.view.updateState(next)
        if (!this.loading && !prior.doc.eq(next.doc)) save(fromDoc(next.doc), tr.getMeta('images'))
      },
    })
  }
  private state(blocks: Block[]) {
    return EditorState.create({
      schema,
      doc: toDoc(blocks),
      plugins: [
        uniqueIds,
        history(),
        keymap({
          Enter: enter,
          'Mod-b': toggleMark(schema.marks.strong),
          'Mod-z': undo,
          'Mod-y': redo,
          'Mod-Shift-z': redo,
        }),
        keymap(baseKeymap),
      ],
    })
  }
  show(blocks: Block[], readonly: boolean, same: boolean) {
    this.loading = true
    this.view.setProps({ editable: () => !readonly })
    const prev = this.view.state
    if (!same || !prev.doc.eq(toDoc(blocks))) {
      let state = this.state(blocks)
      if (same) {
        const pos = Math.min(prev.selection.from, state.doc.content.size)
        state = state.apply(state.tr.setSelection(TextSelection.near(state.doc.resolve(pos))))
      }
      this.view.updateState(state)
    }
    this.loading = false
  }
  format(kind: Kind) {
    const { state, dispatch } = this.view
    const { from, to } = state.selection
    const tr = state.tr
    const toggle = state.selection.$from.parent.attrs.kind === kind
    state.doc.nodesBetween(from, to, (n, pos) => {
      if (n.type.name === 'line')
        tr.setNodeMarkup(pos, undefined, { ...n.attrs, kind: toggle ? 'text' : kind, checked: false })
    })
    dispatch(tr)
    this.focus()
  }
  apply(name: string) {
    const { state, dispatch } = this.view
    const cmd: Record<string, Command> = { undo, redo, bold: toggleMark(schema.marks.strong) }
    if (cmd[name]) cmd[name](state, dispatch)
    else if (['s', 'm', 'l'].includes(name)) {
      const { from, to, empty } = state.selection
      const tr = state.tr,
        type = schema.marks.size,
        mark = type.create({ v: name })
      if (empty) {
        tr.removeStoredMark(type)
        if (name !== 'm') tr.addStoredMark(mark)
      } else {
        tr.removeMark(from, to, type)
        if (name !== 'm') tr.addMark(from, to, mark)
      }
      dispatch(tr)
    } else this.format(name as Kind)
    this.focus()
  }
  // For the open note keep list changes in the same undo history as typing.
  setTask(id: string, checked: boolean) {
    if (!this.view.editable || this.view.composing) return
    const { state, dispatch } = this.view
    let pos = -1
    state.doc.forEach((node, offset) => {
      if (node.attrs.kind === 'check' && node.attrs.id === id) pos = offset
    })
    if (pos < 0) return
    const attrs = state.doc.nodeAt(pos)!.attrs
    if (attrs.checked !== checked) dispatch(state.tr.setNodeMarkup(pos, undefined, { ...attrs, checked }))
  }
  revealTask(id: string) {
    const rows = this.view.dom.querySelectorAll<HTMLElement>('[data-kind="check"]')
    for (const row of rows) {
      if (row.dataset.block !== id) continue
      row.scrollIntoView({ block: 'center', inline: 'nearest' })
      row.querySelector<HTMLElement>('.marker')?.focus({ preventScroll: true })
      break
    }
  }
  private search = ''
  highlight(query: string, reveal = false) {
    if (query !== this.search) {
      this.search = query
      this.view.setProps({ decorations: query ? (state) => matches(state.doc, query) : undefined })
    }
    if (query && reveal) {
      this.view.dom.querySelector('.hit')?.scrollIntoView({ block: 'center', inline: 'nearest' })
    }
  }
  pictures(images: StoredImage[], position?: number) {
    if (!images.length || !this.view.editable) return
    const { state, dispatch } = this.view
    const tr = insertPictures(
      state,
      images.map((image) => image.id),
      position,
    )
    dispatch(tr.setMeta('images', images).scrollIntoView())
    this.focus()
  }
  focus() {
    this.view.focus()
  }
}
