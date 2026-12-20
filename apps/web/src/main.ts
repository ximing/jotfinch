import 'prosemirror-view/style/prosemirror.css'
import './style.css'
import { openDB } from './db'
import { Editor } from './editor'
import { icon } from './icons'
import { newNote, lines, uuid, type Note } from './model'
import { Workspace } from './sync'
import { type User, identify, leaveAccount, signIn, oidcEnabled, spaceKey } from './accounts'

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
let ws: Workspace,
  editor: Editor,
  active: Note | undefined,
  drawn = '',
  scope = 'all',
  renderTimer = 0
let user: User | undefined
let closed = false
const customFolders = new Set<string>()
const pref = (key: string) => spaceKey(user, key)
const all = () => [...ws.notes.values()].map((r) => r.note)
const folders = () =>
  [
    ...new Set([
      ...customFolders,
      ...all()
        .map((n) => n.folder)
        .filter(Boolean),
    ]),
  ].sort((a, b) => a.localeCompare(b, 'zh-CN'))
const folder = () => (scope.startsWith('f:') ? scope.slice(2) : '')
const category = () => (scope === 'trash' ? '最近删除' : scope === 'all' ? '全部备忘录' : folder())
function filtered() {
  const term = search.value.trim().toLowerCase()
  return all()
    .filter(
      (n) =>
        n.deleted === (scope === 'trash') &&
        (!folder() || n.folder === folder()) &&
        (!term || lines(n).join(' ').toLowerCase().includes(term)),
    )
    .sort((a, b) => Number(b.pinned) - Number(a.pinned) || b.updatedAt - a.updatedAt)
}
function nav(where: string, key: string, label: string, kind: string, count: number) {
  const btn = element('button')
  btn.append(icon(kind), element('span', label), element('small', String(count)))
  btn.classList.toggle('selected', scope === key)
  btn.onclick = () => selectScope(key)
  $(where).append(btn)
}
function drawList() {
  const notes = all(),
    visible = filtered()
  $('section').textContent = category()
  $('inbox').replaceChildren()
  $('folders').replaceChildren()
  const alive = notes.filter((n) => !n.deleted)
  nav('inbox', 'all', '全部备忘录', 'note', alive.length)
  nav('inbox', 'trash', '最近删除', 'trash', notes.length - alive.length)
  for (const name of folders())
    nav('folders', 'f:' + name, name, 'folder', alive.filter((n) => n.folder === name).length)
  const today = new Date().setHours(0, 0, 0, 0),
    yesterday = today - 86400000
  let group = ''
  const fragment = document.createDocumentFragment()
  for (const n of visible) {
    const label = n.pinned
      ? '置顶'
      : n.updatedAt >= today
        ? '今天'
        : n.updatedAt >= yesterday
          ? '昨天'
          : n.updatedAt >= today - 6 * 86400000
            ? '过去 7 天'
            : '更早'
    if (group !== label) {
      const heading = element('h3', label)
      if (label === '置顶') heading.prepend(icon('pin'))
      fragment.append(heading)
      group = label
    }
    const [title, ...body] = lines(n)
    const b = element('button', '', 'row')
    b.classList.toggle('selected', n.id === active?.id)
    const summary = element('span', '', 'summary')
    summary.append(
      element('time', (n.updatedAt >= today ? TIME : SHORT).format(n.updatedAt)),
      element('span', body[0] || '无附加文本'),
    )
    b.append(element('strong', title || '新备忘录'), summary)
    if (n.folder && scope === 'all') {
      const path = element('span', n.folder, 'location')
      path.prepend(icon('folder'))
      b.append(path)
    }
    b.onclick = () => openNote(ws.notes.get(n.id)?.note)
    fragment.append(b)
  }
  if (!visible.length)
    fragment.append(
      element(
        'div',
        search.value ? '没有找到匹配的备忘录' : scope === 'trash' ? '没有最近删除的备忘录' : '还没有备忘录',
        'no-notes',
      ),
    )
  list.replaceChildren(fragment)
  $('count').textContent = visible.length + ' 条备忘录'
}
function showEditor() {
  const n = active
  const readonly = !n || n.deleted
  $('writing-tools').hidden = readonly
  $('note-tools').hidden = readonly
  $('restore').hidden = !n?.deleted
  $('page').hidden = !n
  $('blank').hidden = !!n
  if (!n) {
    $('blank').textContent = '未选择备忘录'
    return
  }
  $('date').textContent = DATE.format(n.updatedAt)
  $('breadcrumb').textContent = n.folder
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
    const first = filtered()[0]
    if (first) openNote(first, false)
  }
  clearTimeout(renderTimer)
  renderTimer = window.setTimeout(drawList, 45)
}
function openNote(n?: Note, show = true) {
  formats.hidden = true
  active = n
  if (n) localStorage.setItem(pref('note'), n.id)
  $('page').scrollTop = 0
  if (show && n) app.classList.add('editing')
  showEditor()
  drawList()
}
function selectScope(key: string) {
  app.classList.remove('drawer', 'editing')
  search.value = ''
  scope = key
  localStorage.setItem(pref('scope'), scope)
  list.scrollTop = 0
  openNote(filtered()[0] ?? (scope === 'trash' ? undefined : newNote(folder())), false)
}
function create() {
  if (scope === 'trash') selectScope('all')
  search.value = ''
  list.scrollTop = 0
  openNote(newNote(folder()))
  editor.focus()
}
function mutate(values: Partial<Note>) {
  if (active) ws.edit({ ...active, ...values }, true)
}
function changeDeletion(deleted: boolean) {
  mutate({ deleted })
  app.classList.remove('editing')
  openNote(filtered()[0] ?? (scope === 'trash' ? undefined : newNote(folder())), false)
}
async function insert(file: File) {
  if (!active || active.deleted) return
  if (!['image/png', 'image/jpeg', 'image/webp'].includes(file.type) || !file.size || file.size > 10485760) {
    toast('请选择 10 MiB 以内的 PNG、JPEG 或 WebP 图片')
    return
  }
  const note = active.id,
    id = uuid()
  try {
    await ws.saveImage(id, file)
    if (active?.id === note) editor.picture(id)
  } catch {
    toast('图片保存失败，请检查浏览器储存空间')
  }
}

async function transition(switching: boolean) {
  if (closed) return
  closed = true
  clearTimeout(renderTimer)
  dialog.close()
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
      element('p', '在 Mac、Android 和浏览器上同步备忘录。'),
      element('p', '本机笔记单独保留，登录后不会自动上传。', 'privacy'),
    )
  }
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
  const moving = mode === 'move'
  $('heading').textContent = moving ? '移动备忘录' : '新建文件夹'
  $('error').textContent = ''
  fields.replaceChildren()
  const input = element('input')
  input.autocomplete = 'off'
  input.maxLength = 80
  input.required = !moving
  input.placeholder = moving ? '或新建文件夹' : '文件夹名称'
  let choice: HTMLSelectElement | undefined
  if (moving) {
    choice = element('select')
    choice.setAttribute('aria-label', '目标文件夹')
    for (const name of ['', ...folders()]) {
      const option = element('option', name || '未分类')
      option.value = name
      choice.append(option)
    }
    choice.value = active?.folder || ''
    fields.append(choice)
  }
  fields.append(input)
  logout.hidden = true
  submit.disabled = false
  submit.textContent = moving ? '移动' : '新建'
  $<HTMLFormElement>('form').onsubmit = (e) => {
    e.preventDefault()
    const name = input.value.trim() || choice?.value || ''
    if (!moving && !name) return
    if (name) {
      customFolders.add(name)
      localStorage.setItem(pref('folders'), JSON.stringify([...customFolders]))
    }
    if (moving) {
      mutate({ folder: name })
      if (folder() && folder() !== name) selectScope(scope)
    } else selectScope('f:' + name)
    drawList()
    dialog.close()
  }
  dialog.showModal()
  input.focus()
}
function sidebar() {
  if (matchMedia('(max-width: 970px)').matches) app.classList.toggle('drawer')
  else {
    app.classList.toggle('collapsed')
    localStorage.setItem(pref('collapsed'), String(app.classList.contains('collapsed')))
  }
}
function bindings() {
  const actions: Record<string, () => void> = {
    sidebar,
    new: create,
    addFolder: () => modal('folder'),
    settings: () => modal('settings'),
    close: () => dialog.close(),
    move: () => modal('move'),
    pin: () => mutate({ pinned: !active?.pinned }),
    remove: () => changeDeletion(true),
    restore: () => changeDeletion(false),
    format: () => (formats.hidden = !formats.hidden),
    image: () => file.click(),
    back: () => {
      app.classList.remove('editing')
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
  })
  file.onchange = () => {
    if (file.files?.[0]) void insert(file.files[0])
    file.value = ''
  }
  search.oninput = drawList
  search.onkeydown = (e) => {
    if (e.key === 'Enter' && filtered()[0]) openNote(filtered()[0])
  }
  document.onkeydown = (e) => {
    if (closed || dialog.open || e.isComposing) return
    if (e.key === 'Escape') {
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
    dialog.close()
    void ws.leave().finally(() => location.replace('/'))
  })
  await ws.load()
  editor = new Editor(
    $('editor'),
    (blocks) => {
      if (active && !active.deleted) ws.edit({ ...active, blocks })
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
  const notes = filtered()
  openNote(
    notes.find((n) => n.id === localStorage.getItem(pref('note'))) ??
      notes[0] ??
      (scope === 'trash' ? undefined : newNote(folder())),
    false,
  )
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
