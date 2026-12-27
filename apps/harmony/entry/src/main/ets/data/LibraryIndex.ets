import { relationalStore } from '@kit.ArkData'
import { Block, Note } from './Model'
import { atomic, Bindings, execute, scan } from './Sql'

export interface FolderItem {
  name: string
  count: number
}

export interface Counts {
  all: number
  pinned: number
  trash: number
  folders: FolderItem[]
}

export interface Preview {
  id: string
  target: string
  title: string
  summary: string
  updatedAt: number
  pinned: boolean
  folder: string
  hasChecks: boolean
  task: boolean
  checked: boolean
}

export interface Filter {
  section: string
  folder: string
  tasks: boolean
  query: string
}

export interface Matches {
  total: number
  remaining: number
}

export interface LibraryReader {
  counts(): Counts
  matches(filter: Filter): Matches
  rows(filter: Filter, offset: number, limit: number): Preview[]
  live(ids: string[]): string[]
  exportIds(): string[]
  ocrText(attachmentId: string): string
}

export function plain(block: Block): string {
  return block.type === 'image' ? '图片' : block.runs.map(run => run.text).join('').trim()
}

export function titleOf(note: Note): string {
  for (const block of note.blocks) {
    const text = plain(block)
    if (text) return text.slice(0, 100)
  }
  return '无标题'
}

// Resolve a search hit only when opening it. Re-check against the current body
// since the user might tap a result just as an incoming edit moves a paragraph.
export function targetOf(note: Note, row: Preview, query: string,
  ocrLookup?: (attachmentId: string) => string): string {
  if (row.task) return row.target
  const term = query.trim().toLowerCase()
  if (!term) return ''
  const textHit = note.blocks.find((b: Block) => plain(b).toLowerCase().includes(term))
  if (textHit) return textHit.id
  if (ocrLookup) {
    const imageHit = note.blocks.find((b: Block) =>
      b.type === 'image' && !!b.attachmentId && ocrLookup(b.attachmentId).toLowerCase().includes(term))
    if (imageHit) return imageHit.id
  }
  return ''
}

export function createIndex(db: relationalStore.RdbStore): void {
  execute(db, 'CREATE TABLE IF NOT EXISTS cards(space TEXT,id TEXT,stamp INTEGER,pinned INTEGER,' +
    'deleted INTEGER,folder TEXT,title TEXT,summary TEXT,checks INTEGER,folderKey TEXT,titleKey TEXT,PRIMARY KEY(space,id))')
  execute(db, 'CREATE INDEX IF NOT EXISTS cardOrder ON cards(space,deleted,pinned DESC,stamp DESC,id)')
  execute(db, 'CREATE INDEX IF NOT EXISTS folderOrder ON cards(space,deleted,folder,pinned DESC,stamp DESC,id)')
  execute(db, 'CREATE TABLE IF NOT EXISTS words(space TEXT,id TEXT,original TEXT,folded TEXT,PRIMARY KEY(space,id))')
  execute(db, 'CREATE TABLE IF NOT EXISTS tasks(space TEXT,id TEXT,block TEXT,position INTEGER,' +
    'label TEXT,checked INTEGER,folded TEXT,PRIMARY KEY(space,id,block))')
  execute(db, 'CREATE INDEX IF NOT EXISTS taskOrder ON tasks(space,checked,id,position)')
  execute(db, 'CREATE TABLE IF NOT EXISTS image_ocr(space TEXT,id TEXT,text TEXT,folded TEXT,PRIMARY KEY(space,id))')
  execute(db, 'CREATE TABLE IF NOT EXISTS note_images(space TEXT,id TEXT,block TEXT,attachmentId TEXT,' +
    'PRIMARY KEY(space,id,block))')
  execute(db, 'CREATE INDEX IF NOT EXISTS noteImageAttach ON note_images(space,attachmentId)')
  execute(db, 'CREATE INDEX IF NOT EXISTS pendingNotes ON notes(space,dirty,blocked,stamp)')
  execute(db, 'CREATE INDEX IF NOT EXISTS pendingImages ON media(space,active)')
}

async function backfillNoteImages(db: relationalStore.RdbStore): Promise<void> {
  let done = false
  try {
    scan(db, "SELECT v FROM meta WHERE space='device' AND k='imageIndexVersion'", [], (row: string[]) => {
      if (row[0] === '1') done = true
    })
  } catch (_) {
    return
  }
  if (done) return
  let last = 0
  while (true) {
    const spaces: string[] = []
    const notes: Note[] = []
    try {
      atomic(db, () => {
        scan(db, "SELECT n.rowid,n.space,n.body FROM notes n WHERE n.rowid>? AND instr(n.body,'\"attachmentId\"')>0 " +
          'AND NOT EXISTS (SELECT 1 FROM note_images ni WHERE ni.space=n.space AND ni.id=n.id) ' +
          'ORDER BY n.rowid LIMIT 48',
          [last], (row: string[]) => {
            last = Number(row[0])
            spaces.push(row[1])
            notes.push(JSON.parse(row[2]) as Note)
          })
        for (let i = 0; i < notes.length; i++) new LibraryIndex(db, spaces[i]).syncImages(notes[i])
        if (notes.length < 48) {
          execute(db, "INSERT OR REPLACE INTO meta VALUES ('device','imageIndexVersion','1')", [])
        }
      })
    } catch (_) {
      throw new Error('无法建立备忘索引')
    }
    if (notes.length < 48) return
    await new Promise<void>((resolve) => { setTimeout(() => resolve(), 0) })
  }
}

// Upgrading an existing installation is resumable. Only missing cards are
// decoded and each short transaction closes its cursor before writing.
export async function backfillIndex(db: relationalStore.RdbStore): Promise<void> {
  let last = 0
  while (true) {
    const spaces: string[] = []
    const notes: Note[] = []
    try {
      atomic(db, () => {
        scan(db, 'SELECT n.rowid,n.space,n.body FROM notes n WHERE n.rowid>? AND NOT EXISTS ' +
          '(SELECT 1 FROM cards c WHERE c.space=n.space AND c.id=n.id) ORDER BY n.rowid LIMIT 48',
          [last], (row: string[]) => {
            last = Number(row[0])
            spaces.push(row[1])
            notes.push(JSON.parse(row[2]) as Note)
          })
        for (let i = 0; i < notes.length; i++) new LibraryIndex(db, spaces[i]).put(notes[i])
      })
    } catch (_) {
      throw new Error('无法建立备忘索引')
    }
    if (notes.length < 48) break
    await new Promise<void>((resolve) => { setTimeout(() => resolve(), 0) })
  }
  await backfillNoteImages(db)
}

class Query {
  tasks: boolean
  term: string
  sql: string
  args: Bindings

  constructor(space: string, filter: Filter) {
    this.tasks = filter.tasks && filter.section !== 'trash'
    this.term = filter.query.trim().toLowerCase()
    this.args = [space, Number(filter.section === 'trash')]
    this.sql = ' FROM cards c'
    if (this.tasks) this.sql += ' JOIN tasks t ON t.space=c.space AND t.id=c.id'
    else if (this.term) this.sql += ' JOIN words w ON w.space=c.space AND w.id=c.id'
    this.sql += ' WHERE c.space=? AND c.deleted=?'
    if (filter.section === 'pinned') this.sql += ' AND c.pinned=1'
    if (filter.section === 'folder') {
      this.sql += ' AND c.folder=?'
      this.args.push(filter.folder)
    }
    if (this.term) {
      // instr, unlike LIKE, treats user-entered "%" and "_" literally.
      if (this.tasks) {
        this.sql += ' AND (instr(c.folderKey,?) OR instr(t.folded,?) OR instr(c.titleKey,?))'
        this.args.push(this.term, this.term, this.term)
      } else {
        this.sql += ' AND (instr(c.folderKey,?) OR instr(w.folded,?) OR EXISTS(' +
          'SELECT 1 FROM note_images ni JOIN image_ocr o ON o.space=ni.space AND o.id=ni.attachmentId ' +
          'WHERE ni.space=c.space AND ni.id=c.id AND instr(o.folded,?)>0))'
        this.args.push(this.term, this.term, this.term)
      }
    }
  }
}

export class LibraryIndex implements LibraryReader {
  private db: relationalStore.RdbStore
  private space: string

  constructor(db: relationalStore.RdbStore, space: string) {
    this.db = db
    this.space = space
  }

  // The caller owns the note transaction. Keep large searchable text out of
  // card rows so ordinary scrolls never fetch or parse rich-text bodies.
  put(note: Note, previous?: Note): void {
    const lines = note.blocks.map(plain)
    const visible = lines.filter((text: string) => text.length > 0)
    const title = (visible[0] || '无标题').slice(0, 100)
    const summary = (visible.slice(1, 4).join('  ') || note.folder || '默认').slice(0, 140)
    const words = lines.join('\n')
    const id = note.id
    const oldLines = previous?.blocks.map(plain)
    if (!oldLines || oldLines.join('\n') !== words) {
      execute(this.db, 'INSERT OR REPLACE INTO words VALUES (?,?,?,?)',
        [this.space, id, words, words.toLowerCase()])
    }
    // Updating a title must not rewrite every checkbox of a long checklist.
    const old = new Map<string, number>()
    if (previous) {
      previous.blocks.forEach((block: Block, i: number) => {
        if (block.type === 'check' && oldLines?.[i]) old.set(block.id, i)
      })
    } else {
      execute(this.db, 'DELETE FROM tasks WHERE space=? AND id=?', [this.space, id])
    }
    let checks = false
    for (let i = 0; i < note.blocks.length; i++) {
      const block = note.blocks[i]
      if (block.type !== 'check' || !lines[i]) continue
      checks = true
      const previousIndex = old.get(block.id)
      old.delete(block.id)
      if (previous && previousIndex === i && previous.blocks[i].checked === block.checked &&
        oldLines?.[i] === lines[i]) continue
      execute(this.db, 'INSERT OR REPLACE INTO tasks VALUES (?,?,?,?,?,?,?)',
        [this.space, id, block.id, i, lines[i], Number(block.checked), lines[i].toLowerCase()])
    }
    old.forEach((_index: number, blockId: string) => {
      execute(this.db, 'DELETE FROM tasks WHERE space=? AND id=? AND block=?', [this.space, id, blockId])
    })
    this.syncImages(note, previous)
    execute(this.db, 'INSERT OR REPLACE INTO cards VALUES (?,?,?,?,?,?,?,?,?,?,?)',
      [this.space, id, note.updatedAt, Number(note.pinned), Number(note.deleted), note.folder, title, summary,
        Number(checks), note.folder.toLowerCase(), title.toLowerCase()])
  }

  syncImages(note: Note, previous?: Note): void {
    const id = note.id
    const old = new Map<string, string>()
    if (previous) {
      for (const block of previous.blocks) {
        if (block.type === 'image' && block.attachmentId) old.set(block.id, block.attachmentId)
      }
    } else {
      execute(this.db, 'DELETE FROM note_images WHERE space=? AND id=?', [this.space, id])
    }
    for (const block of note.blocks) {
      if (block.type !== 'image' || !block.attachmentId) continue
      const prevAttachment = old.get(block.id)
      old.delete(block.id)
      if (previous && prevAttachment === block.attachmentId) continue
      execute(this.db, 'INSERT OR REPLACE INTO note_images VALUES (?,?,?,?)',
        [this.space, id, block.id, block.attachmentId])
    }
    old.forEach((_attachmentId: string, blockId: string) => {
      execute(this.db, 'DELETE FROM note_images WHERE space=? AND id=? AND block=?', [this.space, id, blockId])
    })
  }

  putOcr(attachmentId: string, text: string): void {
    const clean = text.replace(/\r\n?/g, '\n').trim()
    execute(this.db, 'INSERT OR REPLACE INTO image_ocr VALUES (?,?,?,?)',
      [this.space, attachmentId, clean, clean.toLowerCase()])
  }

  ocrText(attachmentId: string): string {
    let text = ''
    scan(this.db, 'SELECT text FROM image_ocr WHERE space=? AND id=?', [this.space, attachmentId],
      (row: string[]) => { text = row[0] })
    return text
  }

  missingOcrIds(limit: number = 32): string[] {
    const ids: string[] = []
    const bound = Math.max(1, Math.floor(limit))
    scan(this.db, 'SELECT ni.attachmentId FROM note_images ni ' +
      'JOIN cards c ON c.space=ni.space AND c.id=ni.id ' +
      'WHERE ni.space=? AND c.deleted=0 AND NOT EXISTS ' +
      '(SELECT 1 FROM image_ocr o WHERE o.space=ni.space AND o.id=ni.attachmentId) ' +
      'GROUP BY ni.attachmentId ORDER BY max(c.stamp) DESC, ni.attachmentId LIMIT ?',
      [this.space, bound], (row: string[]) => { ids.push(row[0]) })
    return ids
  }

  counts(): Counts {
    const totals: Counts = { all: 0, pinned: 0, trash: 0, folders: [] }
    const sql = "SELECT '' AS label UNION SELECT name FROM folders WHERE space=? UNION " +
      'SELECT folder FROM cards WHERE space=? AND deleted=0'
    scan(this.db, 'SELECT f.label,count(c.id),coalesce(sum(c.pinned),0) FROM (' + sql +
      ') f LEFT JOIN cards c ON c.space=? AND c.deleted=0 AND c.folder=f.label GROUP BY f.label ORDER BY f.label',
      [this.space, this.space, this.space], (row: string[]) => {
        const count = Number(row[1])
        totals.folders.push({ name: row[0], count })
        totals.all += count
        totals.pinned += Number(row[2])
      })
    scan(this.db, 'SELECT count(*) FROM cards WHERE space=? AND deleted=1',
      [this.space], (row: string[]) => { totals.trash = Number(row[0]) })
    return totals
  }

  matches(filter: Filter): Matches {
    const q = new Query(this.space, filter)
    const fields = q.tasks ? 'count(*),coalesce(sum(1-t.checked),0)' : 'count(*),0 AS remaining'
    const result: Matches = { total: 0, remaining: 0 }
    scan(this.db, 'SELECT ' + fields + q.sql, q.args, (row: string[]) => {
      result.total = Number(row[0])
      result.remaining = Number(row[1])
    })
    return result
  }

  rows(filter: Filter, offset: number, limit: number): Preview[] {
    const q = new Query(this.space, filter)
    const args: Bindings = []
    let fields = "c.title,c.summary,c.checks,'' AS target,0 AS done"
    if (q.tasks) {
      fields = "substr(t.label,1,160),CASE WHEN c.title=t.label THEN coalesce(nullif(c.folder,''),'默认') " +
        'ELSE c.title END,0 AS checklist,t.block,t.checked'
    } else if (q.term) {
      fields = 'c.title,CASE WHEN instr(w.folded,?)>0 THEN replace(substr(w.original,' +
        "max(1,instr(w.folded,?)-12),140),char(10),'  ') ELSE coalesce((SELECT '[图片识字] ' || " +
        "replace(substr(o.text,max(1,instr(o.folded,?)-12),120),char(10),'  ') FROM note_images ni " +
        'JOIN image_ocr o ON o.space=ni.space AND o.id=ni.attachmentId ' +
        'WHERE ni.space=c.space AND ni.id=c.id AND instr(o.folded,?)>0 LIMIT 1),c.folder) END,' +
        "c.checks,'' AS target,0 AS done"
      args.push(q.term, q.term, q.term, q.term)
    }
    const order = q.tasks ? 't.checked,c.pinned DESC,c.stamp DESC,c.id,t.position' : 'c.pinned DESC,c.stamp DESC,c.id'
    const sql = 'SELECT c.id,c.stamp,c.pinned,c.folder,' + fields + q.sql + ' ORDER BY ' + order + ' LIMIT ? OFFSET ?'
    const result: Preview[] = []
    scan(this.db, sql, args.concat(q.args, [limit, offset]), (row: string[]) => {
      result.push({
        id: row[0], updatedAt: Number(row[1]), pinned: row[2] === '1', folder: row[3],
        title: row[4], summary: row[5], hasChecks: row[6] === '1', target: row[7],
        task: q.tasks, checked: row[8] === '1'
      })
    })
    return result
  }

  private ids(sql: string, args: Bindings): string[] {
    const ids: string[] = []
    scan(this.db, 'SELECT id FROM cards WHERE space=? AND deleted=0 ' + sql, args,
      (row: string[]) => { ids.push(row[0]) })
    return ids
  }

  live(ids: string[]): string[] {
    const found = new Set<string>()
    for (let i = 0; i < ids.length; i += 300) {
      const page = ids.slice(i, i + 300)
      const args: Bindings = [this.space]
      const sql = 'AND id IN (' + page.map(() => '?').join(',') + ')'
      for (const id of this.ids(sql, args.concat(page))) found.add(id)
    }
    return ids.filter((id: string) => found.has(id))
  }

  exportIds(): string[] {
    return this.ids('ORDER BY stamp DESC,id', [this.space])
  }
}
