import { asset } from '@kit.AssetStoreKit'
import { BusinessError } from '@kit.BasicServicesKit'
import { cryptoFramework } from '@kit.CryptoArchitectureKit'
import { util } from '@kit.ArkTS'

export const DEFAULT_SERVER = 'https://jotfinch.aimo.plus'

export interface Account {
  server: string
  id: string
  user: string
  email?: string
  key: string
}

export interface Attempt {
  server: string
  verifier: string
  state: string
  started: number
}

function bytes(value: string): Uint8Array {
  return util.TextEncoder.create().encodeInto(value)
}

function secretQuery(alias: string): asset.AssetMap {
  const query: asset.AssetMap = new Map<asset.Tag, asset.Value>()
  query.set(asset.Tag.ALIAS, bytes(alias))
  return query
}

export function readSecret(alias: string): string {
  const query = secretQuery(alias)
  query.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL)
  try {
    const values = asset.querySync(query)
    if (!values.length) return ''
    return util.TextDecoder.create().decodeToString(values[0].get(asset.Tag.SECRET) as Uint8Array)
  } catch (error) {
    if ((error as BusinessError).code === asset.ErrorCode.NOT_FOUND) return ''
    throw new Error('无法访问安全存储，请解锁设备后重试')
  }
}

export function putSecret(alias: string, value: string): void {
  const attrs = secretQuery(alias)
  attrs.set(asset.Tag.SECRET, bytes(value))
  attrs.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_FIRST_UNLOCKED)
  attrs.set(asset.Tag.SYNC_TYPE, asset.SyncType.NEVER)
  attrs.set(asset.Tag.CONFLICT_RESOLUTION, asset.ConflictResolution.OVERWRITE)
  try {
    asset.addSync(attrs)
  } catch (_) {
    throw new Error('无法保存会话，请解锁设备后重试')
  }
}

export function removeSecret(alias: string): void {
  try {
    asset.removeSync(secretQuery(alias))
  } catch (error) {
    if ((error as BusinessError).code !== asset.ErrorCode.NOT_FOUND) {
      throw new Error('无法清除安全存储')
    }
  }
}

function base64url(data: Uint8Array): string {
  return new util.Base64Helper().encodeToStringSync(data).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '')
}

function nonce(): string {
  try {
    return base64url(cryptoFramework.createRandom().generateRandomSync(32).data)
  } catch (_) {
    throw new Error('无法初始化登录请求')
  }
}

export function digest(value: string): string {
  try {
    const md = cryptoFramework.createMd('SHA256')
    md.updateSync({ data: bytes(value) })
    return base64url(md.digestSync().data)
  } catch (_) {
    throw new Error('无法校验登录信息')
  }
}

export function attemptFor(input: string): Attempt {
  const server = input.trim().replace(/\/+$/, '').toLowerCase()
  const parts = /^https:\/\/([a-z0-9.-]{1,253})(?::([1-9][0-9]{0,4}))?$/.exec(server)
  if (!parts || Number(parts[2] || 443) > 65535 ||
    !parts[1].split('.').every((s: string) => /^[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?$/.test(s))) {
    throw new Error('请输入 HTTPS 服务地址，不要包含路径')
  }
  return { server: server, started: Date.now(), verifier: nonce(), state: nonce() }
}

export function loginUrl(attempt: Attempt, switching: boolean): string {
  // The deployed server accepts only "android" and "mac". Use the native
  // mobile flow, including explicit browser-session confirmation on switch.
  return attempt.server + '/api/auth/oidc/start?client=android&challenge=' + digest(attempt.verifier) +
    '&state=' + attempt.state + (switching ? '&switch=1' : '')
}

export function validatedCode(attempt: Attempt, uri: string, now: number): string {
  const prefix = 'jotfinch://auth/callback?'
  if (!uri.startsWith(prefix) || uri.includes('#') || now < attempt.started || now - attempt.started > 600000) {
    return ''
  }
  const fields = uri.substring(prefix.length).split('&')
  if (fields.length !== 2 || !fields.includes('state=' + attempt.state)) return ''
  const code = fields.find((field: string) => /^code=[A-Za-z0-9._~-]{1,512}$/.test(field))
  return code ? code.slice(5) : ''
}
