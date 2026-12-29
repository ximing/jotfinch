import 'prosemirror-view/style/prosemirror.css'
import './style.css'
import { openDB } from './db'
import { Editor } from './editor'
import { icon } from './icons'
import { newNote, lines, line, type Note } from './model'
import { collectImages, download } from './images'
import { exportNotes } from './markdown'
import { enableDrop } from './drop'
import { showHistory } from './versions'
import { highlight, snippet } from './search'
import { library, folderTint, pageSize, toggleTask, type Entry } from './library'
import { Workspace } from './sync'
import { type User, identify, leaveAccount, signIn, oidcEnabled, spaceKey } from './accounts'
import {
  type ThemeMode,
  THEME_LABELS,
  THEME_ORDER,
  applyTheme,
  initTheme,
  nextTheme,
  readTheme,
  saveTheme,
} from './theme'

const $ = <T extends HTMLElement = HTMLElement>(id: string) => document.getElementById(id) as T
function element<K extends keyof HTMLElementTagNameMap>(tag: K, value = '', cls = '') {
  const e = document.createElement(tag)
  e.textContent = value
  e.className = cls
  return e
}
const mobile = () => matchMedia('(max-width: 720px)').matches
const app = $('app'),
  list = $('list'),
  search = $<HTMLInputElement>('search'),
  formats = $('formats')
const dialog = $<HTMLDialogElement>('dialog'),
  fields = $('fields'),
  submit = $<HTMLButtonElement>('submit'),
  logout = $<HTMLButtonElement>('logout')
const file = $<HTMLInputElement>('file')
const options = $('options')
const selecting = new Set<string>()
let multi = false
function selection(on: boolean) {
  multi = on
  selecting.clear()
}
function menu(on = false) {
  options.hidden = !on
  $('more').setAttribute('aria-expanded', String(on))
}
function closeDialogs() {
  for (const d of document.querySelectorAll<HTMLDialogElement>('dialog[open]')) d.close()
}
const DATE = new Intl.DateTimeFormat('zh-CN', {
  year: 'numeric',
  month: 'long',
  day: 'numeric',
  hour: '2-digit',
  minute: '2-digit',
  hourCycle: 'h23',
})
const TIME = new Intl.DateTimeFormat('zh-CN', { hour: '2-digit', minute: '2-digit', hourCycle: 'h23' })
const SHORT = new Intl.DateTimeFormat('zh-CN', { month: 'short', day: 'numeric' })
const collator = new Intl.Collator('zh-CN')
let notice = 0
function toast(s: string) {
  clearTimeout(notice)
  $('notice').textContent = s
  $('notice').hidden = false
  notice = window.setTimeout(() => ($('notice').hidden = true), 3500)
}
for (const el of document.querySelectorAll<HTMLElement>('[data-icon]')) {
  el.append(icon(el.dataset.icon!))
  if (el.title) el.setAttribute('aria-label', el.title)
}
let themeMode: ThemeMode = readTheme()
const themeIcon = (mode: ThemeMode) => (mode === 'light' ? 'sun' : mode === 'dark' ? 'moon' : 'theme')
function syncThemeUI(mode: ThemeMode) {
  const toggle = $<HTMLButtonElement>('theme-toggle')
  if (toggle) {
    const label = '外观主题：' + THEME_LABELS[mode] + '（点击切换）'
    toggle.replaceChildren(icon(themeIcon(mode)))
    toggle.title = label
    toggle.setAttribute('aria-label', label)
  }
  for (const btn of fields.querySelectorAll<HTMLButtonElement>('[data-theme-mode]')) {
    const selected = btn.dataset.themeMode === mode
    btn.classList.toggle('active', selected)
    btn.setAttribute('aria-pressed', String(selected))
  }
}
function setTheme(mode: ThemeMode) {
  themeMode = mode
  saveTheme(mode)
  applyTheme(mode)
  syncThemeUI(mode)
}
initTheme()
syncThemeUI(themeMode)
let ws: Workspace,
  editor: Editor,
  active: Note | undefined,
  drawn = '',
  scope = 'all',
  renderTimer = 0,
  searchTimer = 0
let user: User | undefined
let closed = false
const customFolders = new Set<string>()
const pref = (key: string) => spaceKey(user, key)
function* all() {
  for (const row of ws.notes.values()) yield row.note
}
let tasks = false
let taskId = ''
const snapshot = () => library(all(), customFolders, scope, search.value, tasks)
const folders = () => [...snapshot().counts.keys()].filter(Boolean).sort(collator.compare)
const folder = () => (scope.startsWith('f:') ? scope.slice(2) : '')
function category() {
  if (scope === 'trash') return '最近删除'
  if (scope === 'pinned') return '已置顶'
  if (scope === 'all') return tasks ? '全部待办' : '全部备忘'
  return folder() || '默认'
}
function nav(where: string, key: string, label: string, kind: string, count: number) {
  const btn = element('button')
  const glyph = icon(kind)
  if (key.startsWith('f:')) {
    btn.dataset.folder = key.slice(2)
    glyph.style.color = folderTint(btn.dataset.folder)
  } else if (key === 'all') btn.dataset.folder = ''
  btn.append(glyph, element('span', label), element('small', String(count)))
  btn.classList.toggle('selected', scope === key)
  if (scope === key) btn.setAttribute('aria-current', 'page')
  btn.onclick = () => selectScope(key)
  $(where).append(btn)
}

function openEntry(entry: Entry, show = true) {
  const current = ws.notes.get(entry.note.id)?.note
  if (current) openNote(current, show, entry.task?.id)
}

function card(entry: Entry, query: string, previews: WeakMap<Note, string[]>) {
  const { note: n, task } = entry
  const content = previews.get(n) ?? lines(n)
  if (task) previews.set(n, content)
  const first = content[0]
  const title = entry.label || first || '无标题'
  const secondary = task ? [first === title ? n.folder || '默认' : first] : content.slice(1, query ? undefined : 2)
  const detail = snippet(secondary, query) || n.folder || '默认'
  const b = element('button', '', 'row')
  b.draggable = !n.deleted && !task
  b.dataset.note = n.id
  b.style.setProperty('--tint', folderTint(n.folder))
  const chosen = multi ? selecting.has(n.id) : n.id === active?.id && (!task || task.id === taskId)
  b.classList.toggle('selected', chosen)
  if (multi) {
    b.setAttribute('aria-pressed', String(chosen))
    b.append(element('i', '', 'pick'))
  } else if (chosen) b.setAttribute('aria-current', 'true')
  const top = element('span', '', 'row-heading')
  const name = element('strong')
  highlight(name, snippet([title], query).slice(0, 160), query)
  top.append(name)
  if (n.pinned) top.append(icon('pin'))
  const summary = element('span', '', 'summary')
  const preview = element('span')
  const rejected = ws.notes.get(n.id)?.rejected
  if (rejected) {
    preview.textContent = '仅存本机，修改内容后重试'
    preview.className = 'blocked'
  } else {
    highlight(preview, detail.slice(0, 160), query)
  }
  const today = n.updatedAt >= new Date().setHours(0, 0, 0, 0)
  summary.append(element('time', (today ? TIME : SHORT).format(n.updatedAt)))
  if (!task && n.blocks.some(block => block.type === 'check')) summary.append(icon('check'))
  summary.append(preview)
  b.append(top, summary)
  b.onclick = (event) => {
    if (!n.deleted && !task && (multi || event.metaKey || event.ctrlKey)) {
      multi = true
      if (selecting.has(n.id)) selecting.delete(n.id)
      else selecting.add(n.id)
      drawList()
      if (!event.detail) list.querySelector<HTMLElement>('[data-note="' + n.id + '"]')?.focus()
    } else openEntry(entry)
  }
  if (!task) return b
  const container = element('div', '', 'task-row')
  const toggle = element('button', '', 'toggle-task')
  toggle.dataset.task = JSON.stringify([n.id, task.id])
  toggle.append(icon(task.checked ? 'check' : 'circle'))
  toggle.setAttribute('role', 'checkbox')
  toggle.setAttribute('aria-checked', String(task.checked))
  toggle.setAttribute('aria-label', (task.checked ? '标为未完成 ' : '标为已完成 ') + title.slice(0, 100))
  toggle.onclick = () => {
    const current = ws.notes.get(n.id)?.note
    if (!current || current.deleted) return
    if (current.id === active?.id) {
      editor.setTask(task.id, !task.checked)
      return
    }
    const changed = toggleTask(current, task.id, !task.checked)
    if (changed) ws.edit(changed, true)
  }
  container.append(toggle, b)
  return container
}

let rowLimit = pageSize
function resetList() {
  rowLimit = pageSize
  list.scrollTop = 0
}
function drawList() {
  clearTimeout(renderTimer)
  const { rows, counts, live, pinned, trash, remaining } = snapshot()
  const query = search.value.trim()
  const deleted = scope === 'trash'
  if (multi) {
    const ids = new Set(rows.map(({ note }) => note.id))
    for (const id of selecting) if (!ids.has(id)) selecting.delete(id)
  }
  $('section').textContent = category()
  $('count').textContent = tasks ? remaining + ' 项未完成' : rows.length + ' 条'
  $('select').hidden = tasks || deleted || (!multi && !rows.length)
  $('select').textContent = multi ? '取消' : '选择'
  $('select').title = multi ? '取消选择' : '选择多条备忘'
  for (const button of document.querySelectorAll<HTMLButtonElement>('[data-action="new"]')) {
    button.hidden = deleted || multi
    button.title = tasks ? '新建待办' : '新建备忘'
    button.setAttribute('aria-label', button.title)
  }
  for (const button of document.querySelectorAll<HTMLButtonElement>('.views button'))
    button.setAttribute('aria-pressed', String((button.dataset.action === 'tasks') === tasks))
  $('batch').hidden = !multi
  $('selection-count').textContent = '已选 ' + selecting.size + ' 条'
  $<HTMLButtonElement>('move-selection').disabled = !selecting.size
  list.classList.toggle('selecting', multi)
  list.dataset.disabled = String(deleted)
  $('inbox').replaceChildren()
  $('folders').replaceChildren()
  nav('inbox', 'all', '全部备忘', 'note', live)
  nav('inbox', 'pinned', '已置顶', 'pin', pinned)
  nav('inbox', 'trash', '最近删除', 'trash', trash)
  for (const name of [...counts.keys()].sort(collator.compare))
    nav('folders', 'f:' + name, name || '默认', 'folder', counts.get(name)!)

  // Format only the visible batches. Keep select-all and search on the complete set.
  const focusedTask = list.querySelector<HTMLElement>('.toggle-task:focus')?.dataset.task
  const previews = new WeakMap<Note, string[]>()
  const fragment = document.createDocumentFragment()
  const append = (start: number, into: DocumentFragment) => {
    for (const entry of rows.slice(start, rowLimit)) into.append(card(entry, query, previews))
  }
  append(0, fragment)
  if (!rows.length) {
    const empty = element('div', '', 'no-notes')
    const mark = element('img')
    mark.src = '/finch.svg'
    mark.alt = ''
    const label = query ? '没有找到匹配的内容' : deleted ? '最近删除为空' : scope === 'pinned' ?
      '尚无置顶备忘' : tasks ? '还没有待办' : '从一条备忘开始'
    empty.append(mark, element('strong', label))
    if (!deleted && scope !== 'pinned' && !query) empty.append(element('span', tasks ? '点下方 ＋ 添加一件事' : '点下方 ＋ 记下想法'))
    fragment.append(empty)
  }
  list.replaceChildren(fragment)
  if (focusedTask) {
    const toggles = list.querySelectorAll<HTMLElement>('.toggle-task')
    for (const toggle of toggles) {
      if (toggle.dataset.task === focusedTask) toggle.focus({ preventScroll: true })
    }
  }
  list.onscroll = () => {
    if (rowLimit >= rows.length || list.scrollHeight - list.scrollTop - list.clientHeight > 360) return
    const start = rowLimit
    rowLimit += pageSize
    const more = document.createDocumentFragment()
    append(start, more)
    list.append(more)
  }
}
function showEditor() {
  const n = active
  const readonly = !n || n.deleted
  $('writing-tools').hidden = readonly
  $('note-tools').hidden = readonly
  $('more').hidden = !n || !ws.notes.has(n.id)
  $('page').dataset.disabled = String(readonly)
  $('restore').hidden = !n?.deleted
  $('page').hidden = !n
  $('blank').hidden = !!n
  if (!n) {
    $('blank').textContent = '未选择备忘录'
    return
  }
  $('date').textContent = DATE.format(n.updatedAt)
  $('breadcrumb').textContent = n.folder
  $('mobile-folder').textContent = n.deleted ? '最近删除' : n.folder || '默认'
  const pin = document.querySelector<HTMLButtonElement>('[data-action=pin]')!
  pin.classList.toggle('active', n.pinned)
  pin.title = n.pinned ? '取消置顶' : '置顶'
  pin.setAttribute('aria-label', pin.title)
  const empty = !lines(n).length
  $('editor').classList.toggle('empty', empty)
  if (!editor.view.composing) editor.show(n.blocks, !!n.deleted, drawn === n.id)
  drawn = n.id
}
function refresh(changes?: string[]) {
  if (closed) return
  for (const el of document.querySelectorAll<HTMLElement>('.sync-state')) {
    el.textContent = !user && el.closest('.list-footer') ? '统一登录' : ws.status()
  }
  if (!changes?.length) return
  if (active && changes.includes(active.id)) {
    active = ws.notes.get(active.id)?.note
    showEditor()
  } else if (!active || (!ws.notes.has(active.id) && !editor.view.hasFocus())) {
    const first = snapshot().rows[0]
    if (first) openEntry(first, false)
  }
  clearTimeout(renderTimer)
  renderTimer = window.setTimeout(drawList, 45)
}
function openNote(n?: Note, show = true, target = '') {
  clearTimeout(searchTimer)
  taskId = target || (tasks ? n?.blocks.find(b => b.type === 'check')?.id ?? '' : '')
  formats.hidden = true
  menu()
  if (active && active.id !== n?.id) ws.leaveNote(active.id)
  active = n
  if (n) localStorage.setItem(pref('note'), n.id)
  $('page').scrollTop = 0
  if (show && n) app.classList.add('editing')
  showEditor()
  if (n) editor.highlight(search.value.trim(), show && !target)
  if (target && show) editor.revealTask(target)
  drawList()
}
function draft() {
  const note = newNote(folder())
  note.pinned = scope === 'pinned'
  if (tasks) note.blocks = [line('check')]
  return note
}
function firstInScope() {
  const first = snapshot().rows[0]
  if (first) openEntry(first, false)
  else openNote(scope === 'trash' ? undefined : draft(), false)
}
function selectScope(key: string, showTasks = tasks) {
  tasks = showTasks && key !== 'trash'
  localStorage.setItem(pref('tasks'), String(tasks))
  selection(false)
  app.classList.remove('drawer', 'editing')
  search.value = ''
  scope = key
  localStorage.setItem(pref('scope'), scope)
  resetList()
  firstInScope()
}
function create() {
  selection(false)
  if (scope === 'trash') selectScope('all')
  search.value = ''
  resetList()
  openNote(draft())
  editor.focus()
}
function mutate(values: Partial<Note>) {
  if (active) ws.edit({ ...active, ...values }, true)
}
function changeDeletion(deleted: boolean) {
  mutate({ deleted })
  app.classList.remove('editing')
  firstInScope()
}
async function insert(files: File[], event?: DragEvent) {
  if (!active || active.deleted || closed) return
  const note = active.id
  const position = event
    ? (editor.view.posAtCoords({ left: event.clientX, top: event.clientY })?.pos ??
      editor.view.state.doc.content.size)
    : undefined
  try {
    const images = await collectImages(files)
    if (closed) return
    if (active?.id !== note || active.deleted) return toast('已切换备忘录，未插入图片。')
    editor.pictures(images, position)
  } catch (e) {
    if (!closed) toast(e instanceof Error ? e.message : '图片保存失败，请检查浏览器存储空间。')
  }
}

async function imagesToNote(files: File[], target = folder()) {
  try {
    const images = await collectImages(files)
    if (!images.length || closed) return
    const note = newNote(target)
    note.blocks.push(...images.map((image) => ({ ...line('image'), attachmentId: image.id })), line())
    selection(false)
    tasks = false
    localStorage.setItem(pref('tasks'), 'false')
    scope = target ? 'f:' + target : 'all'
    localStorage.setItem(pref('scope'), scope)
    search.value = ''
    list.scrollTop = 0
    app.classList.remove('drawer')
    ws.edit(note, true, images)
    openNote(ws.notes.get(note.id)?.note)
    editor.focus()
  } catch (e) {
    if (!closed) toast(e instanceof Error ? e.message : '图片保存失败。')
  }
}

async function openHistory() {
  if (!active || closed) return
  const id = active.id
  try {
    const versions = await ws.db.history(id)
    if (closed || active?.id !== id || document.querySelector('dialog[open]')) return
    showHistory(
      versions,
      (id) => ws.image(id),
      (version) => ws.restore(version),
      (note) => {
        if (closed) return
        selection(false)
        search.value = ''
        scope = note.folder ? 'f:' + note.folder : 'all'
        localStorage.setItem(pref('scope'), scope)
        openNote(note)
        toast('已恢复。恢复前的内容保留在历史版本中。')
      },
    )
  } catch {
    if (!closed) toast('暂时无法读取本机历史。')
  }
}
let exporting = false
async function exportActive() {
  if (!active || closed || exporting) return
  exporting = true
  try {
    const { name, body } = await exportNotes([active], (id) => ws.image(id))
    if (!closed) download(name, body)
  } catch (e) {
    if (!closed) toast(e instanceof Error ? e.message : '导出失败。')
  } finally {
    exporting = false
  }
}

async function moveNotes(ids: string[], name: string) {
  const count = await ws.move(ids, name)
  if (closed) return
  selection(false)
  if (scope.startsWith('f:') && folder() !== name && active && ids.includes(active.id)) selectScope(scope)
  else drawList()
  if (count) toast('已移动 ' + count + ' 条备忘录到“' + (name || '默认') + '”')
}

async function transition(switching: boolean) {
  if (closed) return
  closed = true
  clearTimeout(renderTimer)
  clearTimeout(searchTimer)
  closeDialogs()
  app.hidden = true
  search.value = ''
  $('notice').hidden = true
  $('gate').textContent = switching ? '正在连接统一登录…' : '正在退出登录…'
  $('gate').hidden = false
  await ws.leave()
  if (user) await leaveAccount(user.id)
  if (switching) {
    try {
      await signIn()
      return
    } catch {}
  }
  location.replace('/')
}

function accountDialog() {
  const form = $<HTMLFormElement>('form')
  dialog.classList.add('account')
  $('heading').textContent = user ? '账号与同步' : '统一登录'
  fields.replaceChildren()
  const mark = element('img')
  mark.src = '/finch.svg'
  mark.alt = ''
  fields.append(mark, element('h3', user?.name || '让备忘录随身走'))
  if (user) {
    fields.append(element('p', user.email, 'email'), element('p', ws.status(), 'account-state'))
    fields.append(element('p', '退出后，本机草稿会留在这个账号下。再次登录同一账号即可接着写。'))
  } else {
    fields.append(
      element('p', '在鸿蒙、Mac、Android 和浏览器上同步备忘。'),
      element('p', '本机笔记单独保留，登录后不会自动上传。', 'privacy'),
    )
  }
  const themeSection = element('div', '', 'theme-setting')
  const themeGroup = element('div', '', 'theme-switch')
  themeGroup.setAttribute('role', 'group')
  themeGroup.setAttribute('aria-label', '外观主题')
  for (const mode of THEME_ORDER) {
    const btn = element('button', '', 'theme-option')
    btn.type = 'button'
    btn.dataset.themeMode = mode
    btn.append(icon(themeIcon(mode)), element('span', THEME_LABELS[mode]))
    btn.onclick = () => setTheme(mode)
    themeGroup.append(btn)
  }
  themeSection.append(element('span', '外观主题', 'theme-label'), themeGroup)
  fields.append(themeSection)
  syncThemeUI(themeMode)
  const message = $('error')
  message.textContent = ''
  submit.disabled = false
  logout.hidden = !user
  logout.onclick = () => void transition(false)
  submit.textContent = user ? '切换账号' : '使用 Aimo 统一登录'
  form.onsubmit = async (event) => {
    event.preventDefault()
    if (submit.disabled) return
    submit.disabled = true
    message.textContent = ''
    try {
      if (!navigator.onLine) throw Error('offline')
      if (await oidcEnabled()) await transition(true)
      else {
        const pass = fields.querySelector('input')
        if (!pass) {
          fields.replaceChildren(element('p', '本地开发实例使用专用密钥。原有本机笔记将继续单独保存。'))
          const input = element('input')
          input.type = 'password'
          input.autocomplete = 'off'
          input.required = true
          input.placeholder = '开发实例同步密钥'
          fields.append(input)
          input.focus()
          submit.textContent = '连接本地实例'
          return
        }
        const response = await fetch('/api/session', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify({ key: pass.value }),
        })
        pass.value = ''
        if (!response.ok) throw Error('key')
        location.replace('/')
      }
    } catch {
      message.textContent = '暂时无法登录，请检查网络或稍后再试。'
    } finally {
      submit.disabled = false
    }
  }
  dialog.onclose = () => {
    fields.replaceChildren()
    dialog.classList.remove('account')
  }
  dialog.showModal()
}

function modal(mode: string) {
  if (mode === 'settings') {
    accountDialog()
    return
  }
  const batch = mode === 'moveSelection'
  const ids = batch ? [...selecting] : active ? [active.id] : []
  const moving = mode === 'move' || batch
  if (batch && !ids.length) return
  $('heading').textContent = batch ? '移动 ' + ids.length + ' 条备忘录' : moving ? '移动备忘录' : '新建文件夹'
  $('error').textContent = ''
  fields.replaceChildren()
  const input = element('input')
  input.autocomplete = 'off'
  input.maxLength = 60
  input.required = !moving
  input.placeholder = moving ? '或新建文件夹' : '文件夹名称'
  let choice: HTMLSelectElement | undefined
  if (moving) {
    choice = element('select')
    choice.setAttribute('aria-label', '目标文件夹')
    for (const name of ['', ...folders()]) {
      const option = element('option', name || '默认')
      option.value = name
      choice.append(option)
    }
    choice.value = batch ? folder() : active?.folder || ''
    fields.append(choice)
  }
  fields.append(input)
  logout.hidden = true
  submit.disabled = false
  submit.textContent = moving ? '移动' : '新建'
  $<HTMLFormElement>('form').onsubmit = async (e) => {
    e.preventDefault()
    const name = input.value.trim() || choice?.value || ''
    if (!moving && !name) return
    if (name) {
      customFolders.add(name)
      localStorage.setItem(pref('folders'), JSON.stringify([...customFolders]))
    }
    if (moving) {
      if (batch || (ids[0] && ws.notes.has(ids[0]))) {
        submit.disabled = true
        try {
          await moveNotes(ids, name)
        } catch {
          $('error').textContent = '移动失败，请检查本机存储。'
          return
        } finally {
          submit.disabled = false
        }
      } else {
        if (active) active = { ...active, folder: name }
        if (scope.startsWith('f:') && folder() !== name) selectScope(scope)
        else showEditor()
      }
    } else selectScope('f:' + name)
    drawList()
    dialog.close()
  }
  dialog.showModal()
  input.focus()
}
function sidebar() {
  if (matchMedia('(max-width: 1039px)').matches) app.classList.toggle('drawer')
  else {
    app.classList.toggle('collapsed')
    localStorage.setItem(pref('collapsed'), String(app.classList.contains('collapsed')))
  }
}
function bindings() {
  const actions: Record<string, () => void> = {
    sidebar,
    theme: () => setTheme(nextTheme(themeMode)),
    new: create,
    notes: () => { if (tasks) selectScope(scope, false) },
    tasks: () => { if (!tasks) selectScope(scope === 'trash' ? 'all' : scope, true) },
    addFolder: () => modal('folder'),
    settings: () => modal('settings'),
    close: () => dialog.close(),
    move: () => modal('move'),
    select: () => {
      selection(!multi)
      drawList()
    },
    selectAll: () => {
      const notes = snapshot().rows.map(({ note }) => note)
      if (selecting.size === notes.length) selecting.clear()
      else for (const n of notes) selecting.add(n.id)
      drawList()
    },
    moveSelection: () => modal('moveSelection'),
    more: () => menu(!!options.hidden),
    history: () => {
      menu()
      void openHistory()
    },
    export: () => {
      menu()
      void exportActive()
    },
    pin: () => {
      const leaving = scope === 'pinned' && active?.pinned && ws.notes.has(active.id)
      mutate({ pinned: !active?.pinned })
      if (leaving) {
        app.classList.remove('editing')
        firstInScope()
      }
    },
    remove: () => changeDeletion(true),
    restore: () => changeDeletion(false),
    format: () => (formats.hidden = !formats.hidden),
    image: () => file.click(),
    back: () => {
      app.classList.remove('editing')
      if (active) ws.leaveNote(active.id)
      ws.schedule(0)
      editor.view.dom.blur()
    },
  }
  for (const btn of document.querySelectorAll<HTMLButtonElement>('[data-action],[data-format]')) {
    const { action, format } = btn.dataset
    if (format || action === 'format') btn.onmousedown = (e) => e.preventDefault()
    btn.onclick = () => {
      if (format) {
        editor.apply(format)
        formats.hidden = true
      }
      if (action) actions[action]()
    }
  }
  $('scrim').onclick = () => app.classList.remove('drawer')
  document.addEventListener('pointerdown', (e) => {
    if (!(e.target as Element).closest('#formats,[data-action=format]')) formats.hidden = true
    if (!(e.target as Element).closest('#options,#more')) menu()
  })
  file.onchange = () => {
    if (file.files?.length) void insert(Array.from(file.files))
    file.value = ''
  }
  enableDrop({
    disabled: () => closed || !!document.querySelector('dialog[open]'),
    selected: (id) => (multi && selecting.has(id) ? [...selecting] : [id]),
    insert,
    create: imagesToNote,
    move: (ids, target) => void moveNotes(ids, target).catch(() => toast('移动失败，请检查本机存储。')),
  })
  search.oninput = () => {
    resetList()
    clearTimeout(searchTimer)
    searchTimer = window.setTimeout(() => {
      drawList()
      editor.highlight(search.value.trim())
    }, 100)
  }
  search.onkeydown = (e) => {
    if (e.key !== 'Enter' || e.isComposing) return
    const first = snapshot().rows[0]
    if (first) openEntry(first)
  }
  document.onkeydown = (e) => {
    if (closed || document.querySelector('dialog[open]') || e.isComposing) return
    if (e.key === 'Escape') {
      if (multi) {
        selection(false)
        drawList()
      }
      menu()
      formats.hidden = true
      app.classList.remove('drawer')
    }
    if (e.metaKey || e.ctrlKey) {
      if (e.key.toLowerCase() === 'n') {
        e.preventDefault()
        create()
      }
      if (e.key.toLowerCase() === 'f') {
        e.preventDefault()
        app.classList.remove('editing')
        search.focus()
      }
    }
  }
}
async function boot() {
  const result = new URL(location.href).searchParams.get('auth')
  user = await identify()
  if (result) history.replaceState(null, '', '/')
  if (result && result !== 'success') toast('登录未完成，本机笔记已保留。')
  $('who').textContent = user?.name || '统一登录'
  if (user) $('avatar').textContent = Array.from(user.name)[0]?.toUpperCase() || '我'
  else $('avatar').append(icon('gear'))
  $('settings').classList.toggle('guest', !user)
  customFolders.clear()
  for (const folder of JSON.parse(localStorage.getItem(pref('folders')) || '[]')) customFolders.add(folder)
  const db = await openDB(user?.id)
  ws = new Workspace(db, refresh, user?.id, () => {
    if (closed) return
    closed = true
    app.hidden = true
    closeDialogs()
    void ws.leave().finally(() => location.replace('/'))
  })
  await ws.load()
  editor = new Editor(
    $('editor'),
    (blocks, images) => {
      if (active && !active.deleted) ws.edit({ ...active, blocks }, false, images)
    },
    (isComposing) => ws.setComposing(isComposing),
    (id) => ws.image(id),
    (f) => void insert(f),
  )
  bindings()
  $('gate').hidden = true
  app.hidden = false
  scope = localStorage.getItem(pref('scope')) || 'all'
  app.classList.toggle('collapsed', localStorage.getItem(pref('collapsed')) === 'true')
  tasks = scope !== 'trash' && localStorage.getItem(pref('tasks')) === 'true'
  const rows = snapshot().rows
  const saved = localStorage.getItem(pref('note'))
  const entry = rows.find(({ note }) => note.id === saved) ?? rows[0]
  if (entry) openEntry(entry, false)
  else openNote(scope === 'trash' ? undefined : draft(), false)
  if (active && !active.deleted && !mobile() && !user) editor.focus()
  refresh()
  ws.start()
  void navigator.storage?.persist?.().catch(() => false)
}
function fail(message: string) {
  $('gate').hidden = false
  $('gate').textContent = message
}
if (import.meta.env.PROD && 'serviceWorker' in navigator) void navigator.serviceWorker.register('/sw.js')
if (navigator.locks) {
  const waiting = window.setTimeout(() => fail('另一个标签页正在编辑备忘录。关闭它后，这里会自动打开。'), 500)
  void navigator.locks
    .request('jotfinch-editor', async () => {
      clearTimeout(waiting)
      await boot()
      await new Promise<void>((resolve) => addEventListener('pagehide', () => resolve(), { once: true }))
    })
    .catch(() => fail('暂时无法打开本机资料，请允许浏览器使用本地储存并重试。'))
  addEventListener('pageshow', (e) => {
    if (e.persisted) location.reload()
  })
} else void boot().catch(() => fail('请在 HTTPS 或本地主机中打开备忘录，并启用浏览器储存。'))
