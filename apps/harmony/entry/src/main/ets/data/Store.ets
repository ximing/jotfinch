import { common } from '@kit.AbilityKit'
import { relationalStore } from '@kit.ArkData'
import { fileIo as fs } from '@kit.CoreFileKit'
import { http } from '@kit.NetworkKit'
import { EditBurst, NetworkWatch, SyncWork, transient } from './SyncWork'
import { Account, Attempt, DEFAULT_SERVER, attemptFor, loginUrl, putSecret, readSecret, removeSecret,
  validatedCode } from './Credentials'
import { OcrQueue } from './ImageTextIndex'
import { clearSharedIntents, deleteSharedNote, shareNoteIntent } from './IntentsBridge'
import { Journal, createSchema } from './Journal'
import { backfillIndex, LibraryReader } from './LibraryIndex'
import { readWorkspace, Workspace } from './Workspace'
import { Block, Note, uuid, Version } from './Model'
import { Network, Unauthorized, accountSpace, exchange, imagePath, writeImageAsync } from './Network'
import { flushWidgetRefresh, refreshAllForms, scheduleWidgetRefresh } from './WidgetBridge'

let database: Promise<relationalStore.RdbStore> | undefined
let foreground: Store | undefined
const LOGIN = 'jotfinch.login'
export const DB_CHANGED_EVENT = 'jotfinchChanged'

async function open(context: common.Context): Promise<relationalStore.RdbStore> {
  const config: relationalStore.StoreConfig = {
    name: 'jotfinch.db', securityLevel: relationalStore.SecurityLevel.S3
  }
  try {
    const db = await relationalStore.getRdbStore(context, config)
    createSchema(db)
    await backfillIndex(db)
    return db
  } catch (_) {
    throw new Error('无法打开本机数据库')
  }
}

function connection(context: common.Context): Promise<relationalStore.RdbStore> {
  if (!database) {
    database = open(context).catch((error: Error) => {
      database = undefined
      throw error
    })
  }
  return database
}

function directory(context: common.Context, scope: string): string {
  const path = context.filesDir + '/images/' + scope
  try {
    if (!fs.accessSync(path)) fs.mkdirSync(path, true)
    return path
  } catch (_) {
    throw new Error('请检查本机图片存储空间')
  }
}

export function storeFor(context: common.UIAbilityContext): Store {
  if (!foreground) foreground = new Store(context)
  foreground.bind(context)
  return foreground
}

export async function backgroundSync(context: common.Context, cancelled: () => boolean = () => false,
  expectedSpace: string = '', retry: (active: () => boolean) => Promise<void> = async () => {},
  onAbort?: (abort: () => void) => void): Promise<void> {
  const db = await connection(context)
  const meta = new Journal(db, 'device')
  const selected = meta.get('account')
  if (!selected) return
  const account = JSON.parse(selected) as Account
  const journal = new Journal(db, accountSpace(account))
  if (expectedSpace && expectedSpace !== journal.space) return
  // WorkScheduler may use a different process. Re-check the selected session and
  // persistent pause flag before sending each envelope and before applying it.
  const current = (): boolean => !cancelled() && !foreground?.running && !foreground?.flushing &&
    meta.get('account') === selected && journal.get('paused') !== '1'
  if (!current()) return
  // Leave room for an in-flight request and rescheduling before the OS stops
  // this short-lived extension. Text and image receipts are durable per item.
  const until = Date.now() + 85000
  const active = (): boolean => current() && Date.now() < until
  try {
    const token = readSecret(account.key)
    if (!token) return
    const network = new Network(account, token, active)
    onAbort?.(() => { network.abort() })
    let updated = false
    await network.sync(journal, directory(context, journal.space), () => { updated = true })
    if (updated) {
      await refreshAllForms(context, db)
      try {
        db.emit(DB_CHANGED_EVENT)
      } catch (_) { /* Best-effort cross-process refresh notification. */ }
    }
  } catch (error) {
    if (error instanceof Unauthorized && current()) {
      removeSecret(account.key)
      return
    }
    if (current() && journal.hasWork()) await retry(current)
    throw new Error('后台同步未完成')
  }
  if (current() && journal.hasWork()) await retry(current)
}

// A batch always cleans up in its original directory and Journal, even after
// the foreground Store has selected a different account.
function discard(journal: Journal, dir: string, id: string): void {
  try {
    journal.discardImage(id, () => {
      const path = imagePath(dir, id)
      if (fs.accessSync(path)) fs.unlinkSync(path)
    })
  } catch (_) { /* An interrupted cleanup is retried on a later launch. */ }
}

export class ImageBatch {
  private journal: Journal
  private dir: string
  private current: () => boolean
  private ids: string[] = []

  constructor(journal: Journal, dir: string, current: () => boolean) {
    this.journal = journal
    this.dir = dir
    this.current = current
  }

  verify(): void {
    if (!this.current()) throw new Error('账号已变更，请重新选择')
  }

  async stage(data: ArrayBuffer, mime: string): Promise<string> {
    this.verify()
    if (!['image/png', 'image/jpeg', 'image/webp'].includes(mime)) throw new Error('图片格式不支持')
    const id = uuid()
    this.journal.stageImage(id, mime)
    this.ids.push(id)
    await writeImageAsync(imagePath(this.dir, id), data)
    this.verify()
    return id
  }

  rollback(): void {
    for (const id of this.ids) discard(this.journal, this.dir, id)
    this.ids = []
  }
}

export class Store {
  changed: () => void = () => {}
  checkpoint: () => void = () => {}
  notice: (message: string) => void = () => {}
  running: boolean = false
  flushing: boolean = false
  private release: () => void = () => {}
  private work: SyncWork
  private watcher: NetworkWatch = new NetworkWatch()
  private burst: EditBurst = new EditBurst()
  private ocr: OcrQueue = new OcrQueue()
  private sharedIntents: Set<string> = new Set<string>()
  private due: number = 0
  private editing: boolean = false
  private mediaTimer: number = -1
  private transferring: boolean = false
  private transferAgain: boolean = false
  private mediaFailed: boolean = false
  private mediaRetryAt: number = 0
  private context: common.UIAbilityContext
  private db?: relationalStore.RdbStore
  private loading?: Promise<void>
  private journal?: Journal
  private account?: Account
  private token: string = ''
  private ownerVerified: boolean = false
  private sessionNet?: Network
  private dir: string = ''
  private message: string = ''
  private lastServer: string = DEFAULT_SERVER
  private pausedSync: boolean = false
  private locked: boolean = false
  private refused: Set<string> = new Set<string>()
  private busy: boolean = false
  private timer: number = -1
  private stream?: http.HttpRequest
  private retryAt: number = 0
  private streamDelay: number = 1500
  private failures: number = 0
  private epoch: number = 0
  private authEpoch: number = 0
  private again: boolean = false
  private observingDb: boolean = false

  constructor(context: common.UIAbilityContext, localDb?: relationalStore.RdbStore) {
    this.context = context
    this.work = new SyncWork(context.applicationInfo?.name ?? '')
    if (localDb) {
      this.db = localDb
      this.select(undefined, '')
    }
  }

  bind(context: common.UIAbilityContext): void {
    this.context = context
    this.work.setBundleName(context.applicationInfo?.name ?? '')
  }

  get initialized(): boolean { return !!this.journal }

  async ready(): Promise<void> {
    if (this.journal) return
    if (!this.loading) {
      this.loading = this.initialize().finally(() => { this.loading = undefined })
    }
    await this.loading
  }

  private async initialize(): Promise<void> {
    this.db = await connection(this.context)
    const meta = this.meta()
    this.lastServer = meta.get('server') || DEFAULT_SERVER
    const selected = meta.get('account')
    const account = selected ? JSON.parse(selected) as Account : undefined
    this.select(account, account ? readSecret(account.key) : '')
    // Only the foreground singleton imports files. A newly launched process
    // has no live picker batch from the previous process.
    const journal = this.current()
    for (const id of journal.staged()) discard(journal, this.dir, id)
    if (account) {
      const local = this.local()
      const offline = local.current()
      for (const id of offline.staged()) discard(offline, local.dir, id)
    }
    if (this.running) this.start()
  }

  private meta(): Journal {
    if (!this.db) throw new Error('数据库尚未打开')
    return new Journal(this.db, 'device')
  }

  private current(): Journal {
    if (!this.journal) throw new Error('数据库尚未打开')
    return this.journal
  }

  private select(account: Account | undefined, token: string, persist: boolean = false): void {
    if (!this.db) throw new Error('数据库尚未打开')
    const journal = new Journal(this.db, account ? accountSpace(account) : 'local')
    const dir = directory(this.context, journal.space)
    const refused = new Set<string>(journal.blocked())
    const paused = !persist && journal.get('paused') === '1'
    if (persist) {
      this.meta().selectSession(account ? JSON.stringify(account) : '', account?.server || this.lastServer,
        journal.space, this.space)
      this.sharedIntents.clear()
      clearSharedIntents(this.context).catch(() => {})
    }
    this.cancel()
    this.account = account
    this.token = token
    this.ownerVerified = false
    this.locked = false
    this.dir = dir
    this.refused = refused
    this.pausedSync = paused
    this.journal = journal
    if (account) this.lastServer = account.server
    if (persist || this === foreground) this.queueWork(true)
    if (persist || this === foreground) flushWidgetRefresh(this.context, this.db)
    this.changed()
    this.schedule(0)
    this.scheduleOcr()
  }

  local(): Store {
    if (!this.db) throw new Error('数据库尚未打开')
    return this.account ? new Store(this.context, this.db) : this
  }

  get space(): string { return this.journal?.space ?? 'local' }
  get user(): string {
    const name = this.account?.user || ''
    const email = this.account?.email || ''
    return email && name !== email ? name + ' · ' + email : name
  }
  get server(): string { return this.account?.server ?? this.lastServer }
  get paused(): boolean { return this.pausedSync }
  get expired(): boolean { return !!this.account && !this.token && !this.locked }
  get pending(): number { return this.journal?.pending() ?? 0 }
  get library(): LibraryReader { return this.current().library }
  get imageDir(): string { return this.dir }
  get status(): string {
    if (!this.account) return '仅存本机'
    if (this.locked) return '请解锁设备后重试同步'
    if (!this.token) return '登录已过期，请重新登录'
    if (this.pausedSync) return '同步已暂停'
    if (this.refused.size) return '有备忘未能上传，请修改后重试'
    if (this.message) return this.message
    if (this.mediaFailed) return '部分图片待传输，将自动重试'
    if (this.busy || this.transferring) return '同步中'
    return this.pending ? '已存本机，等待同步' : '已同步'
  }

  workspace(): Workspace | undefined {
    return readWorkspace(this.current().get('workspace'))
  }

  saveWorkspace(space: string, state: Workspace): void {
    if (this.space !== space) return
    const journal = this.current()
    const value = JSON.stringify(state)
    if (journal.get('workspace') !== value) journal.set('workspace', value)
  }

  takeConflicts(): Map<string, string> { return this.current().takeConflicts() }
  notes(): Note[] { return this.current().notes() }
  note(id: string): Note | undefined { return this.current().note(id) }
  folders(): string[] { return this.current().folders() }
  blocked(id: string): boolean { return this.refused.has(id) }
  history(id: string): Version[] { return this.current().history(id) }
  version(item: Version): Note | undefined { return this.current().version(item) }
  imagePath(id: string): string { return imagePath(this.imageDir, id) }

  sessionValid(): () => boolean {
    const owner = this.current()
    return () => owner === this.journal
  }

  beginImages(): ImageBatch {
    return new ImageBatch(this.current(), this.dir, this.sessionValid())
  }

  private edited(): void {
    if (this.refused.size) this.refused = new Set<string>(this.current().blocked())
    this.changed()
    scheduleWidgetRefresh(this.context, this.db)
    if (this.token && !this.pausedSync) {
      this.work.update(this.space, true)
      this.schedule(this.burst.delay(Date.now()), true)
    }
  }

  private scheduleOcr(): void {
    if (!this.running || !this.journal) return
    const journal = this.journal
    const dir = this.dir
    this.ocr.schedule(journal.space, journal, (id: string) => imagePath(dir, id), () => {
      if (this.journal === journal) this.changed()
    })
  }

  private shareToSystem(note: Note, force: boolean): void {
    if (note.deleted) {
      this.sharedIntents.delete(note.id)
      deleteSharedNote(this.context, note.id).catch(() => {})
      return
    }
    if (force && !this.sharedIntents.has(note.id)) {
      this.sharedIntents.add(note.id)
      shareNoteIntent(this.context, note, this.space).catch(() => {})
    }
  }

  save(note: Note, forceSnapshot: boolean = false, previous?: Note): Note {
    const result = this.current().save(note, forceSnapshot, previous)
    this.edited()
    this.scheduleOcr()
    this.shareToSystem(result, forceSnapshot)
    return result
  }

  acceptShare(id: string, folder: string, blocks: Block[]): Note {
    const saved = this.current().acceptShare(id, folder, blocks)
    this.edited()
    this.scheduleOcr()
    this.shareToSystem(saved, true)
    return saved
  }

  restore(item: Version): void {
    this.current().restore(item)
    this.edited()
  }

  checkTask(id: string, target: string, checked: boolean): boolean {
    const found = this.current().checkTask(id, target, checked)
    if (found) this.edited()
    return found
  }

  move(ids: string[], folder: string): void {
    this.current().move(ids, folder)
    this.edited()
  }

  addFolder(name: string): void {
    this.current().editFolder('', name.trim())
    this.changed()
    scheduleWidgetRefresh(this.context, this.db)
  }

  renameFolder(from: string, to: string): void {
    if (!from) throw new Error('默认文件夹无法改名')
    this.current().editFolder(from, to.trim())
    this.edited()
  }

  async login(switchAccount: boolean = false, server: string = this.server): Promise<void> {
    const attempt = attemptFor(server)
    if (switchAccount && this.account) this.signOut()
    const stamp = ++this.authEpoch
    const prompt = switchAccount || this.meta().get('switch') === '1'
    putSecret(LOGIN, JSON.stringify(attempt))
    try {
      await this.context.openLink(loginUrl(attempt, prompt))
    } catch (_) {
      if (stamp === this.authEpoch) removeSecret(LOGIN)
      throw new Error('无法打开浏览器')
    }
  }

  async callback(uri: string): Promise<void> {
    const saved = readSecret(LOGIN)
    if (!saved) throw new Error('请重新登录')
    const attempt = JSON.parse(saved) as Attempt
    const code = validatedCode(attempt, uri, Date.now())
    if (!code) throw new Error('登录回调无效或已过期')
    removeSecret(LOGIN)
    const stamp = ++this.authEpoch
    const login = await exchange(attempt, code)
    if (stamp !== this.authEpoch) {
      if (login.token !== this.token) await new Network(login.account, login.token).revoke().catch(() => {})
      return
    }
    const prior = this.account
    const token = this.token
    try {
      putSecret(login.account.key, login.token)
      this.select(login.account, login.token, true)
    } catch (_) {
      removeSecret(login.account.key)
      if (token !== login.token) await new Network(login.account, login.token).revoke().catch(() => {})
      throw new Error('无法保存登录状态')
    }
    if (prior) {
      removeSecret(prior.key)
      if (token && token !== login.token) await new Network(prior, token).revoke().catch(() => {})
    }
  }

  // Switching commits the local sign-out synchronously, before opening the
  // browser. A cancelled login must never reactivate the previous space.
  private signOut(): Promise<void> {
    this.authEpoch++
    const account = this.account
    const token = this.token
    this.select(undefined, '', true)
    removeSecret(LOGIN)
    if (!account) return Promise.resolve()
    removeSecret(account.key)
    if (!token) return Promise.resolve()
    return new Network(account, token).revoke().catch(() => {
      if (!this.account) this.notice('已退出本机，暂时无法通知服务器')
    })
  }

  async logout(): Promise<void> {
    await this.signOut()
  }

  setPaused(value: boolean): void {
    if (!this.account) return
    this.current().set('paused', value ? '1' : '0')
    this.pausedSync = value
    this.cancel()
    this.queueWork(true)
    this.changed()
    this.schedule(0)
  }

  private queueWork(force: boolean = false): void {
    const enabled = !!this.token && !this.pausedSync
    try {
      this.work.update(enabled ? this.space : '', enabled && this.current().hasWork(), force)
    } catch (_) {
      // After a commit the OS job is best effort. Assume work remains if the
      // pending-count query fails so an edit still has a chance to be sent.
      if (enabled) this.work.update(this.space, true, true)
    }
  }

  private onExternalChange = (): void => {
    if (!this.running || !this.journal) return
    this.refused = new Set<string>(this.journal.blocked())
    this.changed()
    if (this.token && !this.pausedSync && this.journal.hasWork()) {
      this.queueWork(true)
      this.schedule(0)
    }
  }

  private startDbWatch(): void {
    if (this.observingDb || !this.db) return
    try {
      this.db.on(DB_CHANGED_EVENT, true, this.onExternalChange)
      this.observingDb = true
    } catch (_) { /* Optional when the RDB runtime does not expose IPC observers. */ }
  }

  private stopDbWatch(): void {
    if (!this.observingDb || !this.db) return
    this.observingDb = false
    try {
      this.db.off(DB_CHANGED_EVENT, true, this.onExternalChange)
    } catch (_) { /* Already closed or unsupported. */ }
  }

  start(): void {
    if (this.flushing) this.cancel()
    this.running = true
    if (!this.journal) return
    this.startDbWatch()
    if (this.account && (this.token || this.locked)) {
      try {
        const nextToken = readSecret(this.account.key)
        if (nextToken !== this.token) {
          this.cancel()
          this.ownerVerified = false
        } else if (this.locked) {
          this.ownerVerified = false
        }
        this.token = nextToken
        this.locked = false
      } catch (_) {
        this.cancel()
        this.token = ''
        this.ownerVerified = false
        this.locked = true
        this.changed()
        return
      }
    }
    this.watcher.start(() => {
      if (!this.running || !this.token || this.pausedSync) return
      this.closeStream()
      this.retryAt = 0
      this.streamDelay = 1500
      this.mediaRetryAt = 0
      this.failures = 0
      this.schedule(0)
    })
    this.queueWork(true)
    this.changed()
    this.schedule(0)
    this.scheduleOcr()
  }

  stop(): void {
    this.running = false
    this.ocr.cancel()
    this.stopDbWatch()
    this.watcher.stop()
    this.cancel()
  }

  async background(): Promise<void> {
    this.checkpoint()
    this.stop()
    if (!this.journal) return
    flushWidgetRefresh(this.context, this.db)
    this.queueWork(true)
    if (!this.account || !this.token || this.pausedSync) return
    const epoch = this.epoch
    this.flushing = true
    const active = (): boolean => this.epoch === epoch && this.flushing
    this.release = transient(() => {
      if (active()) this.cancel()
    })
    const network = new Network(this.account, this.token, active)
    this.sessionNet = network
    let updated = false
    try {
      if (!this.ownerVerified) {
        await network.checkOwner()
        if (!active()) return
        this.ownerVerified = true
      }
      await network.sync(this.current(), this.dir, () => { updated = true }, false)
      if (updated) await refreshAllForms(this.context, this.db)
    } catch (error) {
      if (active() && error instanceof Unauthorized) this.expire()
    } finally {
      if (this.sessionNet === network) this.sessionNet = undefined
      if (active()) {
        this.release()
        this.flushing = false
        this.queueWork(true)
      }
    }
  }

  private closeStream(): void {
    const req = this.stream
    this.stream = undefined
    try {
      req?.destroy()
    } catch (_) { /* Already destroyed. */ }
  }

  private expire(): void {
    this.cancel()
    this.token = ''
    this.ownerVerified = false
    this.queueWork(true)
    if (this.account) {
      try {
        removeSecret(this.account.key)
      } catch (_) {
        this.notice('无法清除已过期会话，请解锁设备后退出账号')
      }
    }
    this.changed()
  }

  private cancel(): void {
    this.epoch++
    this.ocr.cancel()
    this.release()
    this.flushing = false
    clearTimeout(this.timer)
    this.due = 0
    this.burst.reset()
    clearTimeout(this.mediaTimer)
    this.transferring = false
    this.transferAgain = false
    this.mediaFailed = false
    this.mediaRetryAt = 0
    const net = this.sessionNet
    this.sessionNet = undefined
    net?.abort()
    this.closeStream()
    this.busy = false
    this.again = false
    this.retryAt = 0
    this.streamDelay = 1500
    this.failures = 0
    this.message = ''
  }

  private schedule(delay: number, edit: boolean = false): void {
    if (!this.running || !this.token || this.pausedSync) return
    const at = Date.now() + delay
    if (this.due && this.due <= at && !(this.editing && edit)) return
    clearTimeout(this.timer)
    this.due = at
    this.editing = edit
    this.timer = setTimeout(() => { this.sync().catch(() => {}) }, delay)
  }

  private listen(network: Network, journal: Journal): void {
    if (!this.running || this.stream || this.retryAt > Date.now()) return
    const req: http.HttpRequest = network.events((cursor: number) => {
      if (this.stream !== req) return
      this.streamDelay = 1500
      if (cursor > journal.cursor()) this.schedule(50)
    }, () => {
      if (this.stream !== req) return
      this.closeStream()
      const jitter = Math.floor(Math.random() * 500)
      const wait = Math.min(60000, this.streamDelay + jitter)
      this.streamDelay = Math.min(60000, this.streamDelay * 2)
      this.retryAt = Date.now() + wait
      this.schedule(Math.min(4000, wait))
    })
    this.stream = req
  }

  // Images have independent backoff and cannot hold up later text edits.
  private async media(network: Network, journal: Journal, active: () => boolean): Promise<void> {
    if (!active() || this.mediaRetryAt > Date.now()) return
    if (this.transferring) {
      this.transferAgain = true
      return
    }
    clearTimeout(this.mediaTimer)
    this.transferring = true
    let complete = false
    try {
      complete = await network.syncMedia(journal, this.dir, () => {
        if (active()) {
          this.changed()
          this.scheduleOcr()
        }
      })
    } catch (error) {
      if (active() && error instanceof Unauthorized) this.expire()
    } finally {
      if (active()) {
        this.transferring = false
        this.mediaFailed = !complete
        this.mediaRetryAt = complete ? 0 : Date.now() + 15000
        if (this.running && (!complete || this.transferAgain)) {
          this.mediaTimer = setTimeout(() => {
            if (active()) this.media(network, journal, active)
          }, complete ? 0 : 15000)
        }
        this.transferAgain = false
        this.queueWork()
        this.changed()
      }
    }
  }

  async sync(): Promise<void> {
    if (this.running && this.locked) this.start()
    if (!this.account || !this.token || this.pausedSync || this.flushing) return
    this.burst.reset()
    this.due = 0
    clearTimeout(this.timer)
    if (this.busy) {
      this.again = true
      return
    }
    const epoch = this.epoch
    const active = (): boolean => this.epoch === epoch
    const journal = this.current()
    if (!this.sessionNet) {
      this.sessionNet = new Network(this.account, this.token, active)
    }
    const network = this.sessionNet
    this.busy = true
    this.message = ''
    this.changed()
    let delay = 4000
    try {
      if (!this.ownerVerified) {
        await network.checkOwner()
        if (!active()) return
        this.ownerVerified = true
      }
      await network.syncNotes(journal, () => {
        if (active()) {
          this.changed()
          scheduleWidgetRefresh(this.context, this.db)
        }
      }, false)
      if (!active()) return
      this.failures = 0
      this.media(network, journal, active)
      this.scheduleOcr()
      this.listen(network, journal)
      const untilStream = this.retryAt > Date.now() ? this.retryAt - Date.now() : 0
      delay = journal.dirty().length ? 500 : (this.stream ? 60000 : (untilStream > 0 ? Math.min(4000, untilStream) : 4000))
    } catch (error) {
      if (!active()) return
      this.closeStream()
      if (error instanceof Unauthorized) {
        this.expire()
      } else {
        this.message = '已存本机，稍后重试同步'
        this.failures = Math.min(5, this.failures + 1)
        delay = 2000 * Math.pow(2, this.failures)
      }
    } finally {
      if (active()) {
        this.busy = false
        this.refused = new Set<string>(journal.blocked())
        this.queueWork()
        this.changed()
        this.schedule(this.again ? 100 : delay)
        this.again = false
      }
    }
  }
}
