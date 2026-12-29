import { util } from '@kit.ArkTS'
import { BusinessError } from '@kit.BasicServicesKit'
import { fileIo as fs } from '@kit.CoreFileKit'
import { http } from '@kit.NetworkKit'
import { Account, Attempt, digest } from './Credentials'
import { Journal } from './Journal'
import { Note, Page, isId, uuid } from './Model'

interface User {
  id: string
  email: string
  name: string
}

interface Exchange {
  client: string
  code: string
  verifier: string
}

interface Session {
  user: User
  token: string
}

export interface Login {
  account: Account
  token: string
}

interface MediaInfo {
  id: string
  contentType: string
  size: number
}

interface Ticket {
  url: string
}

interface Receipt {
  note: Note
}

interface EventData {
  cursor: number
}

export class Unauthorized extends Error {}

class NoRedirect implements http.HttpInterceptor {
  interceptorType: http.InterceptorType = http.InterceptorType.REDIRECTION

  async interceptorHandle(_req: http.HttpRequestContext, _res: http.HttpResponse): Promise<boolean> {
    return false
  }
}

const IMAGE_LIMIT = 10 * 1024 * 1024

export function imagePath(dir: string, id: string): string {
  if (!isId(id)) throw new Error('图片标识无效')
  return dir + '/' + id
}

function matches(buffer: ArrayBuffer): boolean {
  const data = new Uint8Array(buffer)
  if (data.length < 12 || data.length > IMAGE_LIMIT) return false
  const png = [137, 80, 78, 71, 13, 10, 26, 10]
  return (data[0] === 255 && data[1] === 216 && data[2] === 255) ||
    png.every((byte: number, i: number) => byte === data[i]) ||
    (String.fromCharCode(data[0], data[1], data[2], data[3]) === 'RIFF' &&
      String.fromCharCode(data[8], data[9], data[10], data[11]) === 'WEBP')
}

export async function writeImageAsync(path: string, image: ArrayBuffer): Promise<void> {
  if (!matches(image)) throw new Error('图片无效或超过 10 MiB')
  const temp = path + '.' + uuid() + '.part'
  try {
    const file = await fs.open(temp, fs.OpenMode.WRITE_ONLY | fs.OpenMode.CREATE)
    try {
      if (await fs.write(file.fd, image) !== image.byteLength) throw new Error('原图写入不完整')
      await fs.fsync(file.fd)
    } finally {
      await fs.close(file)
    }
    await fs.rename(temp, path)
  } catch (error) {
    try {
      if (await fs.access(temp)) await fs.unlink(temp)
    } catch (_) { /* A failed temporary file is never used as an original. */ }
    if ((error as BusinessError).code !== undefined) throw new Error('原图保存失败，请检查存储空间')
    throw new Error((error as Error).message || '原图保存失败')
  }
}

async function readImageAsync(path: string): Promise<ArrayBuffer> {
  try {
    const file = await fs.open(path, fs.OpenMode.READ_ONLY)
    try {
      const size = (await fs.stat(file.fd)).size
      if (size <= 0 || size > IMAGE_LIMIT) throw new Error('图片大小无效')
      const data = new ArrayBuffer(size)
      if (await fs.read(file.fd, data) !== size) throw new Error('原图读取不完整')
      return data
    } finally {
      await fs.close(file)
    }
  } catch (_) {
    throw new Error('无法读取待上传的原图')
  }
}

function request(): http.HttpRequest {
  const req = http.createHttp()
  try {
    const chain = new http.HttpInterceptorChain()
    if (chain.addChain([new NoRedirect()]) && chain.apply(req)) return req
  } catch (_) { /* No requests may proceed without the redirect guard. */ }
  req.destroy()
  throw new Error('无法限制网络重定向')
}

function options(method: http.RequestMethod, token: string, owner: string): http.HttpRequestOptions {
  const headers: Record<string, string> = {}
  if (token) {
    headers['Authorization'] = 'Bearer ' + token
    headers['X-Jotfinch-User'] = owner
  }
  if (method === http.RequestMethod.POST) headers['Content-Type'] = 'application/json'
  return {
    method: method, header: headers, usingCache: false, connectTimeout: 8000, readTimeout: 15000,
    expectDataType: http.HttpDataType.STRING, maxLimit: 32 * 1024 * 1024
  }
}

function success(code: number, session: boolean = true): void {
  if (session && (code === 401 || code === 403)) throw new Unauthorized('登录已过期，请重新登录')
  if (code < 200 || code >= 300) throw new Error('暂时无法连接服务')
}

async function send(url: string, opts: http.HttpRequestOptions): Promise<http.HttpResponse> {
  const req = request()
  try {
    return await req.request(url, opts)
  } catch (_) {
    throw new Error('网络请求未完成，请稍后重试')
  } finally {
    req.destroy()
  }
}

export async function exchange(attempt: Attempt, code: string): Promise<Login> {
  const data: Exchange = { client: 'android', code: code, verifier: attempt.verifier }
  const opts = options(http.RequestMethod.POST, '', '')
  opts.extraData = JSON.stringify(data)
  const response = await send(attempt.server + '/api/auth/native-exchange', opts)
  success(response.responseCode)
  const session = JSON.parse(response.result as string) as Session
  const user = session.user
  if (!isId(user.id) || typeof session.token !== 'string' || !/^[!-~]{1,256}$/.test(session.token)) {
    throw new Error('登录响应异常')
  }
  const account: Account = {
    server: attempt.server, id: user.id, user: user.name || user.email || user.id,
    email: user.email || '', key: uuid()
  }
  const network = new Network(account, session.token)
  await network.checkOwner()
  return { account: account, token: session.token }
}

export function accountSpace(account: Account): string {
  return digest(account.server + '/' + account.id)
}

export class Network {
  private account: Account
  private token: string
  private active: () => boolean
  private inflight: Set<http.HttpRequest> = new Set<http.HttpRequest>()
  private aborted: boolean = false

  constructor(account: Account, token: string, active: () => boolean = () => true) {
    this.account = account
    this.token = token
    this.active = active
  }

  private releaseRequest(req: http.HttpRequest): void {
    if (!this.inflight.delete(req)) return
    try {
      req.destroy()
    } catch (_) { /* Already destroyed or torn down by OS. */ }
  }

  abort(): void {
    this.aborted = true
    const pending = Array.from(this.inflight)
    this.inflight.clear()
    for (const req of pending) {
      try {
        req.destroy()
      } catch (_) { /* Already destroyed or torn down by OS. */ }
    }
  }

  private async send(url: string, opts: http.HttpRequestOptions): Promise<http.HttpResponse> {
    if (this.aborted || !this.active()) throw new Error('同步已停止')
    const req = request()
    this.inflight.add(req)
    if (this.aborted || !this.active()) {
      this.releaseRequest(req)
      throw new Error('同步已停止')
    }
    try {
      return await req.request(url, opts)
    } catch (_) {
      throw new Error(this.aborted || !this.active() ? '同步已停止' : '网络请求未完成，请稍后重试')
    } finally {
      this.releaseRequest(req)
    }
  }

  private async api(path: string, body: string = '', position: string = ''): Promise<http.HttpResponse> {
    if (this.aborted || !this.active()) throw new Error('同步已停止')
    const opts = options(body ? http.RequestMethod.POST : http.RequestMethod.GET, this.token, this.account.id)
    if (position) {
      const headers = opts.header as Record<string, string>
      headers['X-Jotfinch-Sync'] = position
    }
    if (body) opts.extraData = body
    const response = await this.send(this.account.server + '/api/' + path, opts)
    if (this.aborted || !this.active()) throw new Error('同步已停止')
    if (path !== 'notes' || (response.responseCode < 500 && ![400, 409, 412, 413, 422].includes(response.responseCode))) {
      success(response.responseCode)
    }
    return response
  }

  async checkOwner(): Promise<void> {
    const res = await this.api('auth/me')
    if ((JSON.parse(res.result as string) as Session).user.id !== this.account.id) {
      throw new Unauthorized('请确认登录账号')
    }
  }

  async revoke(): Promise<void> {
    await this.api('auth/logout', '{}')
  }

  events(notify: (cursor: number) => void, ended: () => void): http.HttpRequest {
    const req = request()
    const opts = options(http.RequestMethod.GET, this.token, this.account.id)
    opts.readTimeout = 65000
    const headers = opts.header as Record<string, string>
    headers['Accept'] = 'text/event-stream'
    headers['Accept-Encoding'] = 'identity'
    let buffer = ''
    const decoder = util.TextDecoder.create()
    req.on('dataReceive', (chunk: ArrayBuffer) => {
      buffer += decoder.decodeToString(new Uint8Array(chunk), { stream: true })
      const lines = buffer.split('\n')
      buffer = lines.pop() || ''
      if (buffer.length > 1024) buffer = ''
      for (const line of lines) {
        if (!line.startsWith('data:')) continue
        try {
          const event = JSON.parse(line.slice(5)) as EventData
          if (Number.isSafeInteger(event.cursor)) notify(event.cursor)
        } catch {
          // A malformed hint never advances the durable cursor.
        }
      }
    })
    try {
      req.requestInStream(this.account.server + '/api/events?owner=' + encodeURIComponent(this.account.id), opts)
        .then(ended, ended)
      return req
    } catch (_) {
      req.destroy()
      throw new Error('暂时无法接收变更通知')
    }
  }

  private async transfer(dir: string, id: string, mime: string): Promise<void> {
    const path = imagePath(dir, id)
    if (!mime) {
      try {
        if (await fs.access(path)) return
      } catch (_) {
        throw new Error('暂时无法打开本机图片')
      }
    }
    let signed: http.HttpResponse
    // The ticket endpoint never receives our bearer, even for same-origin requests.
    const opts = options(mime ? http.RequestMethod.PUT : http.RequestMethod.GET, '', '')
    opts.maxLimit = IMAGE_LIMIT
    if (mime) {
      const bytes = await readImageAsync(path)
      const info: MediaInfo = { id: id, contentType: mime, size: bytes.byteLength }
      signed = await this.api('attachments', JSON.stringify(info))
      const headers: Record<string, string> = { 'Content-Type': mime }
      opts.header = headers
      opts.extraData = bytes
    } else {
      signed = await this.api('attachments/' + id)
      opts.expectDataType = http.HttpDataType.ARRAY_BUFFER
    }
    const url = (JSON.parse(signed.result as string) as Ticket).url
    const prefix = this.account.server + '/api/media/'
    if (!url.startsWith(prefix) || !/^[a-zA-Z0-9_-]+$/.test(url.slice(prefix.length))) {
      throw new Error('图片传输地址无效')
    }
    if (this.aborted || !this.active()) throw new Error('同步已停止')
    const result = await this.send(url, opts)
    // A signed image ticket can expire independently of the user session.
    success(result.responseCode, false)
    if (this.aborted || !this.active()) throw new Error('同步已停止')
    if (!mime) await writeImageAsync(path, result.result as ArrayBuffer)
  }

  async sync(journal: Journal, dir: string, updated: () => void, verifyOwner: boolean = true): Promise<boolean> {
    await this.syncNotes(journal, updated, verifyOwner)
    return this.syncMedia(journal, dir, updated)
  }

  async syncNotes(journal: Journal, updated: () => void, verifyOwner: boolean = true): Promise<void> {
    if (journal.space !== accountSpace(this.account)) throw new Error('账号不匹配')
    if (verifyOwner) await this.checkOwner()
    if (journal.recovering()) await this.pull(journal, updated)
    const dirty = journal.dirty()
    let failures = 0
    let sent = 0
    for (const id of dirty) {
      if (this.aborted || !this.active()) return
      if (journal.recovering()) break
      const position = journal.position()
      const payload = journal.freeze(id)
      if (!payload) continue
      const reply = await this.api('notes', payload, position)
      if (reply.responseCode === 412) break
      if (reply.responseCode >= 500) {
        // Keep the frozen request, but allow unrelated writes and a pull.
        if (++failures >= 2) break
      } else if ([400, 413, 422].includes(reply.responseCode)) {
        journal.reject(id, payload)
      } else {
        const receipt = JSON.parse(reply.result as string) as Receipt
        if (journal.ack(id, payload, receipt.note, reply.responseCode === 409)) updated()
      }
      if (++sent === 8 && id !== dirty[dirty.length - 1]) {
        await this.pull(journal, updated)
        sent = 0
      }
    }
    if (dirty.length) updated()
    await this.pull(journal, updated)
    if (failures) throw new Error('部分备忘待重试')
  }

  private async pull(journal: Journal, updated: () => void): Promise<void> {
    do {
      const position = journal.position()
      const response = await this.api('changes?since=' + position.split(':')[0], '', position)
      const page = JSON.parse(response.result as string) as Page
      journal.pull(page, position)
      if (page.notes.length || page.reset) updated()
      if (!page.more) break
      // Give input and cancellation callbacks a turn between page transactions.
      await new Promise<void>((resolve) => { setTimeout(() => resolve(), 0) })
    } while (!this.aborted && this.active())
  }

  async syncMedia(journal: Journal, dir: string, updated: () => void): Promise<boolean> {
    if (journal.space !== accountSpace(this.account)) throw new Error('账号不匹配')
    let complete = true
    for (const id of journal.media()) {
      if (this.aborted || !this.active()) return false
      try {
        const mime = journal.mime(id)
        await this.transfer(dir, id, mime)
        if (this.aborted || !this.active()) return false
        journal.complete(id)
        if (!mime) updated()
      } catch (error) {
        if (error instanceof Unauthorized) throw new Unauthorized('请重新登录')
        complete = false
      }
    }
    return complete
  }
}
