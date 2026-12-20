import type { Note, Row } from './model'
import { accept, contents, freeze, lines, ready } from './model'
import type { Store, StoredImage } from './db'
import { Versions, type Snapshot } from './history'

class Problem extends Error {
  constructor(readonly status: number) {
    super('sync')
  }
}
export class Workspace {
  readonly notes = new Map<string, Row>()
  cursor = 0
  enabled: boolean
  private readonly aborter = new AbortController()
  private stopped = false
  private imageRetry = 0
  private async api<T>(path: string, body?: unknown): Promise<T> {
    const r = await fetch('/api/' + path, {
      method: body ? 'POST' : 'GET',
      credentials: 'same-origin',
      headers: { 'X-Jotfinch-User': this.owner!, ...(body ? { 'Content-Type': 'application/json' } : {}) },
      body: body ? JSON.stringify(body) : undefined,
      signal: AbortSignal.any([this.aborter.signal, AbortSignal.timeout(15000)]),
    })
    if (!r.ok && !(r.status === 409 && path === 'notes')) throw new Problem(r.status)
    return r.json()
  }
  async leave() {
    this.stopped = true
    this.enabled = false
    this.aborter.abort()
    this.closeEvents()
    clearTimeout(this.timer)
    clearTimeout(this.imageRetry)
    await this.db.flush()
  }
  private events?: EventSource
  private timer = 0
  private retry = 1000
  private dirtySince = 0
  private busy = false
  private again = false
  private writing = 0
  private failed = false
  private filesBusy = false
  private pendingImages = false
  private disconnected = false
  private needsLogin = false
  private composing = false
  constructor(
    readonly db: Store,
    readonly update: (changed?: string[]) => void,
    readonly owner?: string,
    readonly expired?: () => void,
  ) {
    this.enabled = Boolean(owner)
  }
  async load() {
    const initial = await this.db.initial()
    for (const row of initial.rows) this.notes.set(row.note.id, row)
    this.cursor = initial.cursor
    this.pendingImages = (await this.db.uploads()).length > 0
  }
  start() {
    window.addEventListener('online', () => {
      this.retry = 1000
      this.wake()
    })
    window.addEventListener('offline', () => {
      this.closeEvents()
      this.update()
    })
    document.addEventListener('visibilitychange', () => {
      if (document.hidden) {
        this.closeEvents()
        this.schedule(0)
      } else this.wake()
    })
    this.wake()
  }
  wake() {
    if (!this.enabled || this.needsLogin || !navigator.onLine || document.hidden) return
    if (!this.events) {
      this.events = new EventSource('/api/events?owner=' + encodeURIComponent(this.owner!))
      this.events.onmessage = (e) => {
        if (JSON.parse(e.data).cursor > this.cursor) this.schedule(0)
      }
      this.events.onerror = () => this.schedule(5000)
    }
    this.schedule(0)
  }
  closeEvents() {
    this.events?.close()
    this.events = undefined
  }
  status() {
    if (this.failed) return '本机保存失败'
    if (this.writing) return '正在保存'
    if (!this.enabled) return '已存本机'
    if (this.needsLogin) return '请重新登录'
    if (!navigator.onLine || this.disconnected) return '离线 · 已存本机'
    const blocked = [...this.notes.values()].find((row) => row.rejected)
    if (blocked) return blocked.rejected === 413 ? '笔记过大 · 已存本机' : '同步异常 · 已存本机'
    if ([...this.notes.values()].some((row) => row.dirty)) return this.busy ? '正在同步' : '本机已存 · 待同步'
    if (this.pendingImages) return '图片待上传'
    return '已同步'
  }
  setComposing(value: boolean) {
    this.composing = value
    if (!value) this.schedule(400)
  }
  private readonly versions = new Versions()
  leaveNote(id: string) {
    this.versions.leave(id)
  }

  async restore(snapshot: Snapshot) {
    const current = this.notes.get(snapshot.note.id)
    if (!current || this.stopped) return
    const note = { ...snapshot.note, rev: current.note.rev, deleted: false, updatedAt: Date.now() }
    await this.persist([{ ...current, note, dirty: true, rejected: undefined }], undefined, true)
    this.schedule(0)
    return note
  }

  async move(ids: Iterable<string>, folder: string) {
    if (this.stopped) return 0
    const rows: Row[] = []
    const updatedAt = Date.now()
    for (const id of new Set(ids)) {
      const row = this.notes.get(id)
      if (!row || row.note.deleted || row.note.folder === folder) continue
      rows.push({ ...row, note: { ...row.note, folder, updatedAt }, dirty: true, rejected: undefined })
    }
    if (rows.length) {
      await this.persist(rows)
      this.schedule(0)
    }
    return rows.length
  }

  edit(note: Note, now = false, images: StoredImage[] = []) {
    if (this.stopped) return
    const row = this.notes.get(note.id)
    if (!row && !lines(note).length) return
    this.persist(
      [{ ...row, note: { ...note, updatedAt: Date.now() }, dirty: true, rejected: undefined }],
      undefined,
      false,
      images,
    )
      .then(() => {
        if (!this.dirtySince) this.dirtySince = Date.now()
        this.schedule(now ? 0 : Math.min(400, Math.max(0, this.dirtySince + 2000 - Date.now())))
      })
      .catch(() => this.fail())
  }
  fail() {
    this.failed = true
    this.update()
  }
  private async persist(rows: Row[], cursor?: number, restoring = false, images: StoredImage[] = []) {
    const snapshots: Snapshot[] = []
    for (const row of rows) {
      const previous = this.notes.get(row.note.id)?.note
      const version = this.versions.capture(previous, row.note, restoring)
      if (version) snapshots.push(version)
      this.notes.set(row.note.id, row)
    }
    this.writing++
    this.update(rows.map((row) => row.note.id))
    try {
      await this.db.save(rows, cursor, snapshots, images)
      if (images.length) this.pendingImages = true
      if (cursor !== undefined) this.cursor = cursor
    } catch (e) {
      this.fail()
      throw e
    } finally {
      this.writing--
      this.update()
    }
  }
  schedule(ms: number) {
    clearTimeout(this.timer)
    if (!this.enabled || !navigator.onLine || this.needsLogin || this.failed) return
    this.timer = window.setTimeout(() => void this.sync(), ms)
  }
  private async sync() {
    if (this.busy) {
      this.again = true
      return
    }
    if (!this.enabled || this.composing || this.failed || !navigator.onLine || this.needsLogin) return
    this.busy = true
    this.dirtySince = 0
    this.update()
    let delay = 0
    try {
      for (const id of [...this.notes.keys()]) {
        const local = this.notes.get(id)!
        if (!local.dirty || local.rejected || !this.enabled || this.composing) continue
        const pending = freeze(local)
        if (!local.pending) await this.persist([{ ...local, pending }])
        let response
        try {
          response = await this.api<{ note: Note; error?: string }>('notes', pending)
        } catch (e) {
          if (e instanceof Problem && [400, 413, 422].includes(e.status)) {
            // A definitive rejection never reached storage. Network failures keep the
            // frozen operation instead, since the server may already have accepted it.
            const current = this.notes.get(id)!
            const edited = contents(current.note) !== contents(pending.note)
            await this.persist([{ ...current, pending: undefined, rejected: edited ? undefined : e.status }])
            if (edited) this.again = true
            continue
          }
          throw e
        }
        if (this.composing || this.stopped) break
        const rows = accept(this.notes.get(id)!, response.note, !!response.error)
        await this.persist(rows)
        if (rows.some((row) => row.dirty)) this.again = true
      }
      let more = true
      while (more && this.enabled && !this.composing) {
        const page = await this.api<{ cursor: number; notes: Note[]; more: boolean }>(
          'changes?since=' + this.cursor,
        )
        if (this.composing || this.stopped) break
        const rows = page.notes
          .filter((n) => {
            const existing = this.notes.get(n.id)
            return !existing || (!existing.dirty && n.rev > existing.note.rev)
          })
          .map(ready)
        if (page.cursor !== this.cursor || rows.length) await this.persist(rows, page.cursor)
        more = page.more
      }
      this.disconnected = false
      this.retry = 1000
      if (!this.filesBusy) void this.uploadImages()
    } catch (e) {
      if (this.stopped) return
      if (e instanceof Problem && e.status === 401) {
        this.needsLogin = true
        this.closeEvents()
        this.expired?.()
      } else {
        this.disconnected = true
        delay = this.retry + Math.floor(Math.random() * 250)
        this.retry = Math.min(60000, this.retry * 2)
      }
    } finally {
      this.busy = false
      if (this.again || delay) this.schedule(delay || 50)
      this.again = false
      this.update()
    }
  }
  async image(id: string): Promise<Blob> {
    const cached = await this.db.getImage(id)
    if (cached) return cached.body
    if (!this.enabled || this.needsLogin) throw new Error('offline')
    const { url } = await this.api<{ url: string }>('attachments/' + encodeURIComponent(id))
    const res = await fetch(url, {
      signal: AbortSignal.any([this.aborter.signal, AbortSignal.timeout(30000)]),
    })
    if (!res.ok) throw new Problem(res.status)
    const body = await res.blob()
    await this.db.image({ id, body, pending: false })
    return body
  }
  private async uploadImages() {
    this.filesBusy = true
    try {
      for (const key of await this.db.uploads()) {
        if (!this.enabled || !navigator.onLine) break
        const file = await this.db.getImage(String(key))
        if (!file?.pending) continue
        const body = file.body
        try {
          const { url } = await this.api<{ url: string }>('attachments', {
            id: file.id,
            size: body.size,
            contentType: body.type,
          })
          const res = await fetch(url, {
            method: 'PUT',
            body,
            headers: { 'Content-Type': body.type },
            signal: AbortSignal.any([this.aborter.signal, AbortSignal.timeout(45000)]),
          })
          if (res.ok) await this.db.image({ ...file, pending: false })
        } catch {
          /* queue remains durable */
        }
      }
      this.pendingImages = (await this.db.uploads()).length > 0
      clearTimeout(this.imageRetry)
      if (this.pendingImages && !this.stopped)
        this.imageRetry = window.setTimeout(() => this.schedule(0), 30000)
    } finally {
      this.filesBusy = false
      this.update()
    }
  }
}
