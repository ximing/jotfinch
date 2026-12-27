import { relationalStore } from '@kit.ArkData'
import { createIndex, LibraryIndex, titleOf } from './LibraryIndex'
import { Block, Note, Operation, Page, Run, Version, conflictCopy, copyNote, destructive, makeNote, rebase, sameBlocks, sameContent,
  uuid, validate } from './Model'
import { atomic, Bindings, execute, scan } from './Sql'

export function createSchema(db: relationalStore.RdbStore): void {
  execute(db, 'CREATE TABLE IF NOT EXISTS meta(space TEXT,k TEXT,v TEXT,PRIMARY KEY(space,k))')
  execute(db, 'CREATE TABLE IF NOT EXISTS notes(space TEXT,id TEXT,body TEXT,base TEXT,flight TEXT,' +
    'dirty INTEGER,blocked INTEGER,folder TEXT,deleted INTEGER,stamp INTEGER,PRIMARY KEY(space,id))')
  execute(db, 'CREATE TABLE IF NOT EXISTS versions(seq INTEGER PRIMARY KEY AUTOINCREMENT,' +
    'space TEXT,id TEXT,stamp INTEGER,body TEXT)')
  execute(db, 'CREATE INDEX IF NOT EXISTS history ON versions(space,id,seq)')
  execute(db, 'CREATE TABLE IF NOT EXISTS conflicts(space TEXT,id TEXT,copy TEXT,PRIMARY KEY(space,copy))')
  execute(db, 'CREATE TABLE IF NOT EXISTS folders(space TEXT,name TEXT,PRIMARY KEY(space,name))')
  execute(db, 'CREATE TABLE IF NOT EXISTS media(space TEXT,id TEXT,mime TEXT,active INTEGER,PRIMARY KEY(space,id))')
  execute(db, 'CREATE TABLE IF NOT EXISTS forms(formId TEXT PRIMARY KEY,kind TEXT,dimension INTEGER,' +
    'space TEXT,section TEXT,folder TEXT,noteId TEXT,temporary INTEGER)')
  createIndex(db)
}

// Each instance has an immutable account scope. A late response cannot write to
// the newly selected account. Every read/write below binds the scope first.
export class Journal {
  readonly space: string
  readonly library: LibraryIndex
  private db: relationalStore.RdbStore

  constructor(db: relationalStore.RdbStore, space: string) {
    this.db = db
    this.space = space
    this.library = new LibraryIndex(db, space)
  }

  private write(sql: string, args: Bindings = []): void {
    const params: Bindings = [this.space]
    execute(this.db, sql, params.concat(args))
  }

  private read(sql: string, args: Bindings = []): string[] {
    const params: Bindings = [this.space]
    const values: string[] = []
    scan(this.db, sql, params.concat(args), (row: string[]) => { values.push(row[0]) })
    return values
  }

  get(key: string): string {
    return this.read('SELECT v FROM meta WHERE space=? AND k=?', [key])[0] || ''
  }

  set(key: string, value: string): void {
    this.write('INSERT OR REPLACE INTO meta VALUES (?,?,?)', [key, value])
  }

  selectSession(account: string, server: string, space: string, previous: string = ''): void {
    atomic(this.db, () => {
      if (previous && previous !== space) {
        new Journal(this.db, previous).set('workspace', '')
        new Journal(this.db, space).set('workspace', '')
      }
      this.set('account', account)
      this.set('space', space)
      this.set('server', server)
      this.set('switch', account ? '0' : '1')
      if (account) new Journal(this.db, space).set('paused', '0')
    })
  }

  notes(): Note[] {
    return this.read('SELECT body FROM notes WHERE space=? ORDER BY stamp DESC,id')
      .map((s: string) => JSON.parse(s) as Note)
  }

  note(id: string): Note | undefined {
    const body = this.read('SELECT body FROM notes WHERE space=? AND id=?', [id])[0]
    return body ? JSON.parse(body) as Note : undefined
  }

  folders(): string[] {
    return this.read('SELECT name FROM folders WHERE space=? UNION SELECT folder FROM notes ' +
      "WHERE space=? AND deleted=0 AND folder<>'' ORDER BY 1", [this.space])
  }

  private keep(folder: string): void {
    this.write('INSERT OR IGNORE INTO folders VALUES (?,?)', [folder])
  }

  editFolder(from: string, name: string): void {
    atomic(this.db, () => {
      const names = this.folders()
      if (from && !names.includes(from)) {
        throw new Error('该文件夹不存在')
      }
      if (!name.trim() || name.length > 60 || /[\x00-\x1f\x7f-\x9f]/.test(name)) {
        throw new Error('请输入 60 字以内的单行名称')
      }
      if (['默认', '全部备忘', '已置顶', '最近删除', '未分类'].includes(name)) {
        throw new Error('这是系统保留的名称')
      }
      if (names.some((s: string) => s !== from && s.toLowerCase() === name.toLowerCase())) {
        throw new Error('该文件夹已存在')
      }
      if (from === name) {
        return
      }
      if (from) {
        this.moveRows(this.read('SELECT id FROM notes WHERE space=? AND folder=? AND deleted=0', [from]), name)
        this.write('DELETE FROM folders WHERE space=? AND name=?', [from])
      }
      this.keep(name)
    })
  }

  acceptShare(id: string, folder: string, blocks: Block[]): Note {
    let next = makeNote(folder)
    atomic(this.db, () => {
      if (!blocks.length || (folder && !this.folders().includes(folder))) throw new Error('保存位置已更改，请重新选择')
      // Read inside the write transaction after the picker returns. An append
      // follows edits to the destination but never revives a deleted note.
      if (id) {
        const target = this.note(id)
        if (!target || target.deleted || target.folder !== folder) throw new Error('原备忘已更改，请重新选择')
        next = target
        next.blocks = next.blocks.concat(blocks)
      } else {
        next.blocks = blocks
      }
      next = this.edit(next, true)
    })
    return next
  }

  checkTask(id: string, target: string, checked: boolean): boolean {
    let found = false
    atomic(this.db, () => {
      const note = this.note(id)
      if (!note || note.deleted) return
      const block = note.blocks.find((b: Block) => b.id === target && b.type === 'check')
      if (!block) return
      found = true
      if (block.checked === checked) return
      block.checked = checked
      this.edit(note, false)
    })
    return found
  }

  move(ids: string[], folder: string): void {
    atomic(this.db, () => {
      if (folder && !this.folders().includes(folder)) {
        throw new Error('该文件夹不存在')
      }
      this.moveRows(ids, folder)
    })
  }

  private moveRows(ids: string[], folder: string): void {
    for (const id of ids) {
      const note = this.note(id)
      if (note && !note.deleted && note.folder !== folder) {
        note.folder = folder
        this.edit(note, false)
      }
    }
  }

  history(id: string): Version[] {
    const items: Version[] = []
    scan(this.db, 'SELECT seq,stamp,body FROM versions WHERE space=? AND id=? ORDER BY seq DESC LIMIT 20',
      [this.space, id], (row: string[]) => {
        items.push({ seq: Number(row[0]), id: id, savedAt: Number(row[1]), title: titleOf(JSON.parse(row[2]) as Note) })
      })
    return items
  }

  version(item: Version): Note | undefined {
    const body = this.read('SELECT body FROM versions WHERE space=? AND id=? AND seq=?', [item.id, item.seq])[0]
    return body ? JSON.parse(body) as Note : undefined
  }

  restore(item: Version): void {
    atomic(this.db, () => {
      const note = this.note(item.id)
      const snapshot = this.version(item)
      if (!note || note.deleted || !snapshot || snapshot.id !== note.id) throw new Error('该版本已过期')
      note.blocks = snapshot.blocks
      this.edit(note, true)
    })
  }

  private remember(old: Note, next: Note, force: boolean): void {
    if (sameBlocks(old, next) && !(!old.deleted && next.deleted)) {
      return
    }
    const now = Date.now()
    if (!force && !destructive(old, next)) {
      const last = Number(this.read('SELECT stamp FROM versions WHERE space=? AND id=? ORDER BY seq DESC LIMIT 1',
        [old.id])[0] || '0')
      if (now >= last && now - last < 60000) {
        return
      }
      if (!old.rev && old.blocks.map((b: Block) => b.runs.map((r: Run) => r.text).join('')).join('').length < 4) {
        return
      }
    }
    this.write('INSERT INTO versions(space,id,stamp,body) VALUES (?,?,?,?)', [old.id, now, JSON.stringify(old)])
    this.write('DELETE FROM versions WHERE space=? AND id=? AND seq NOT IN ' +
      '(SELECT seq FROM versions WHERE space=? AND id=? ORDER BY seq DESC LIMIT 20)', [old.id, this.space, old.id])
  }

  save(note: Note, force: boolean, previous?: Note): Note {
    let saved = copyNote(note)
    atomic(this.db, () => {
      // A keystroke can arrive after a conflict receipt but before the next
      // frame. Continue that exact local version instead of making a third copy.
      if (previous && previous.id === note.id) {
        const id = this.read('SELECT copy FROM conflicts WHERE space=? AND id=? ORDER BY rowid DESC LIMIT 1',
          [note.id])[0]
        const fork = id ? this.note(id) : undefined
        if (fork && sameContent(fork, conflictCopy(previous, fork))) {
          saved = this.edit(conflictCopy(saved, fork), force, fork)
          this.write('DELETE FROM conflicts WHERE space=? AND copy=?', [id])
          return
        }
      }
      saved = this.edit(saved, force, previous)
    })
    return saved
  }

  private edit(note: Note, force: boolean, previous?: Note): Note {
    validate(note)
    const old = this.note(note.id)
    if (!old && note.rev !== 0) {
      throw new Error('请检查当前账号')
    }
    if (old) {
      const next = previous && previous.id === note.id ? rebase(previous, note, old) :
        (old.rev === note.rev ? note : undefined)
      if (!next) {
        return this.edit(conflictCopy(note), false)
      }
      if (sameContent(next, old)) {
        return old
      }
      note = next
      this.remember(old, note, force)
      if (!old.deleted && old.folder && (old.folder !== note.folder || note.deleted)) {
        this.keep(old.folder)
      }
    }
    note.updatedAt = Date.now()
    const dirty = this.space === 'local' ? 0 : 1
    // Preserve base and the immutable in-flight envelope across further keystrokes.
    if (old) {
      execute(this.db, 'UPDATE notes SET body=?,dirty=?,blocked=0,folder=?,deleted=?,stamp=? WHERE space=? AND id=?',
        [JSON.stringify(note), dirty, note.folder, Number(note.deleted), note.updatedAt, this.space, note.id])
      this.library.put(note, old)
    } else {
      this.put(note, '', dirty)
    }
    this.queueImages(note, old)
    return note
  }

  private put(note: Note, base: string, dirty: number, previous?: Note): void {
    this.write("INSERT OR REPLACE INTO notes VALUES (?,?,?,?,'',?,0,?,?,?)",
      [note.id, JSON.stringify(note), base, dirty, note.folder, Number(note.deleted), note.updatedAt])
    this.library.put(note, previous)
  }

  hasWork(): boolean {
    return this.read('SELECT id FROM notes WHERE space=? AND dirty=1 AND blocked=0 LIMIT 1').length > 0 ||
      this.read('SELECT id FROM media WHERE space=? AND active=1 LIMIT 1').length > 0
  }

  pending(): number {
    const notes = this.read('SELECT COUNT(*) FROM notes WHERE space=? AND dirty=1')
    const media = this.read('SELECT COUNT(*) FROM media WHERE space=? AND active=1')
    return Number(notes[0]) + Number(media[0])
  }

  blocked(): string[] {
    return this.read('SELECT id FROM notes WHERE space=? AND blocked=1')
  }

  dirty(): string[] {
    return this.read('SELECT id FROM notes WHERE space=? AND dirty=1 AND blocked=0 ORDER BY stamp LIMIT 100')
  }

  private flight(id: string): string {
    return this.read('SELECT flight FROM notes WHERE space=? AND id=? AND dirty=1 AND blocked=0', [id])[0]
  }

  freeze(id: string): string {
    let payload = ''
    atomic(this.db, () => {
      const flight = this.flight(id)
      if (flight === undefined || flight) {
        payload = flight || ''
        return
      }
      const note = this.note(id)
      if (!note) {
        return
      }
      const op: Operation = { opId: uuid(), note: note }
      const base = this.read('SELECT base FROM notes WHERE space=? AND id=?', [id])[0]
      if (base) {
        op.base = JSON.parse(base) as Note
      }
      payload = JSON.stringify(op)
      execute(this.db, 'UPDATE notes SET flight=? WHERE space=? AND id=?', [payload, this.space, id])
    })
    return payload
  }

  reject(id: string, payload: string): void {
    atomic(this.db, () => {
      const current = this.note(id)
      if (current && this.flight(id) === payload) {
        const sent = (JSON.parse(payload) as Operation).note
        execute(this.db, "UPDATE notes SET flight='',blocked=? WHERE space=? AND id=?",
          [Number(sameContent(current, sent)), this.space, id])
      }
    })
  }

  ack(id: string, payload: string, remote: Note, conflict: boolean): string {
    let fork = ''
    validate(remote)
    if (remote.id !== id || remote.rev === 0) {
      throw new Error('同步回执无效')
    }
    atomic(this.db, () => {
      const current = this.note(id)
      if (!current || this.flight(id) !== payload) {
        return
      }
      const sent = (JSON.parse(payload) as Operation).note
      const merged = conflict ? undefined : rebase(sent, current, remote)
      this.queueImages(remote, current)
      if (!merged) {
        this.remember(current, remote, true)
        this.put(remote, JSON.stringify(remote), 0, current)
        fork = this.edit(conflictCopy(current), false).id
        this.write('INSERT INTO conflicts VALUES (?,?,?)', [id, fork])
      } else {
        this.remember(current, merged, false)
        this.put(merged, JSON.stringify(remote), sameContent(remote, merged) ? 0 : 1, current)
      }
    })
    return fork
  }

  // Persist the redirect in the same transaction as both versions. Background
  // jobs have no page to notify, so only the visible library drains this queue.
  takeConflicts(): Map<string, string> {
    const copies = new Map<string, string>()
    if (!this.read('SELECT id FROM conflicts WHERE space=? LIMIT 1').length) return copies
    atomic(this.db, () => {
      scan(this.db, 'SELECT id,copy FROM conflicts WHERE space=? ORDER BY rowid', [this.space],
        (row: string[]) => { copies.set(row[0], row[1]) })
      this.write('DELETE FROM conflicts WHERE space=?')
    })
    return copies
  }

  cursor(): number {
    return Number(this.get('cursor') || '0')
  }

  pull(page: Page): void {
    atomic(this.db, () => {
      const since = this.cursor()
      if (!Number.isSafeInteger(page.cursor) || page.cursor < since ||
        (page.cursor === since && (page.more || page.notes.length > 0)) || !Array.isArray(page.notes) ||
        typeof page.more !== 'boolean') {
        throw new Error('同步进度无效')
      }
      for (const note of page.notes) {
        validate(note)
        const old = this.note(note.id)
        if (old && (old.rev >= note.rev || this.read('SELECT id FROM notes WHERE space=? AND id=? AND dirty=1',
          [note.id]).length)) {
          continue
        }
        if (old) {
          this.remember(old, note, false)
        }
        this.put(note, JSON.stringify(note), 0, old)
        this.queueImages(note, old)
      }
      if (page.cursor !== since) {
        this.set('cursor', String(page.cursor))
      }
    })
  }

  stageImage(id: string, mime: string): void {
    this.write('INSERT INTO media VALUES (?,?,?,0)', [id, mime])
  }

  staged(): string[] {
    return this.read('SELECT id FROM media WHERE space=? AND active=0')
  }

  discardImage(id: string, remove: () => void): void {
    atomic(this.db, () => {
      if (!this.read('SELECT id FROM media WHERE space=? AND id=? AND active=0', [id]).length) return
      remove()
      this.write('DELETE FROM media WHERE space=? AND id=? AND active=0', [id])
    })
  }

  private queueImages(note: Note, previous?: Note): void {
    if (note.deleted) return
    const known = new Set<string>()
    if (previous && !previous.deleted) {
      for (const block of previous.blocks) {
        if (block.attachmentId) known.add(block.attachmentId)
      }
    }
    for (const block of note.blocks) {
      if (block.attachmentId && !known.has(block.attachmentId)) {
        known.add(block.attachmentId)
        if (this.space === 'local') {
          this.write('DELETE FROM media WHERE space=? AND id=? AND active=0', [block.attachmentId])
          continue
        }
        this.write("INSERT OR IGNORE INTO media VALUES (?,?,'',1)", [block.attachmentId])
        this.write('UPDATE media SET active=1 WHERE space=? AND id=? AND active=0', [block.attachmentId])
      }
    }
  }

  media(): string[] {
    return this.read('SELECT id FROM media WHERE space=? AND active=1 ORDER BY mime DESC')
  }

  mime(id: string): string {
    return this.read('SELECT mime FROM media WHERE space=? AND id=?', [id])[0] || ''
  }

  complete(id: string): void {
    this.write('UPDATE media SET active=2 WHERE space=? AND id=?', [id])
  }
}
