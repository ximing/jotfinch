import { createHash, randomBytes, timingSafeEqual } from 'node:crypto'
import { createRemoteJWKSet, jwtVerify } from 'jose'
import { z } from 'zod'
import type { FastifyInstance, FastifyRequest, FastifyReply } from 'fastify'
import { choicePage, returnPage } from './choice.js'
import type { OidcConfig } from './config.js'
import type { Store, User } from './store.js'
import { ApiError } from './model.js'

export const random = () => randomBytes(32).toString('base64url')
const sha = (s: string) => createHash('sha256').update(s).digest('base64url')
export const same = (a: string, b: string) => timingSafeEqual(Buffer.from(sha(a)), Buffer.from(sha(b)))

const client = z.enum(['android', 'mac'])
const key = z.string().regex(/^[a-zA-Z0-9_-]{43}$/)
const native = z.object({ client, challenge: key, state: z.string().regex(/^[a-zA-Z0-9_-]{32,160}$/) })
type Native = z.infer<typeof native>
type Flow = { nonce: string; verifier: string; binding: string; native?: Native }
type Code = { user: User; native: Native }
function singleUse<T>(ttl: number) {
  const items = new Map<string, { value: T; expires: number }>()
  return {
    issue(value: T) {
      const token = random()
      for (const [id, item] of items) {
        if (item.expires > Date.now() && items.size < 2048) break
        items.delete(id)
      }
      items.set(sha(token), { value, expires: Date.now() + ttl })
      return token
    },
    take(token: string) {
      const id = sha(token)
      const item = items.get(id)
      items.delete(id)
      if (item && item.expires > Date.now()) return item.value
    },
  }
}
async function json(url: string, init?: RequestInit) {
  const response = await fetch(url, { ...init, redirect: 'error', signal: AbortSignal.timeout(10000) })
  if (!response.ok) throw Error('provider')
  return response.json()
}
async function discover(cfg: OidcConfig) {
  const data = z
    .object({
      issuer: z.literal(cfg.issuer),
      authorization_endpoint: z.string(),
      token_endpoint: z.string(),
      jwks_uri: z.string(),
      end_session_endpoint: z.string().optional(),
    })
    .parse(await json(cfg.issuer + '/.well-known/openid-configuration'))
  const root = new URL(cfg.issuer)
  for (const s of [
    data.authorization_endpoint,
    data.token_endpoint,
    data.jwks_uri,
    data.end_session_endpoint,
  ]) {
    if (s === undefined) continue
    const u = new URL(s)
    if (
      u.origin !== root.origin ||
      u.username ||
      u.password ||
      u.hash ||
      u.search ||
      !u.href.startsWith(cfg.issuer + '/')
    )
      throw Error('foreign endpoint')
  }
  return { ...data, keys: createRemoteJWKSet(new URL(data.jwks_uri), { timeoutDuration: 8000 }) }
}

async function identity(
  cfg: OidcConfig,
  provider: Awaited<ReturnType<typeof discover>>,
  flow: Flow,
  code: string,
) {
  const { clientId, clientSecret } = cfg
  const response = await json(provider.token_endpoint, {
    method: 'POST',
    body: new URLSearchParams({
      grant_type: 'authorization_code',
      client_id: clientId,
      client_secret: clientSecret,
      redirect_uri: cfg.redirectUri,
      code_verifier: flow.verifier,
      code,
    }),
  })
  const tokens = z.object({ id_token: z.string(), access_token: z.string() }).parse(response)
  const checks = {
    issuer: cfg.issuer,
    algorithms: ['RS256'],
    requiredClaims: ['sub', 'exp', 'iat'],
    clockTolerance: 5,
  }
  const [{ payload: id }, { payload: access }] = await Promise.all([
    jwtVerify(tokens.id_token, provider.keys, { ...checks, audience: clientId }),
    jwtVerify(tokens.access_token, provider.keys, { ...checks, audience: cfg.audience }),
  ])
  if (
    !id.sub ||
    typeof id.sub !== 'string' ||
    id.sub !== access.sub ||
    typeof id.nonce !== 'string' ||
    !same(id.nonce, flow.nonce) ||
    ((id.azp !== undefined || (Array.isArray(id.aud) && id.aud.length > 1)) && id.azp !== clientId) ||
    (access.azp !== undefined && access.azp !== clientId)
  )
    throw Error('claims')
  const raw = id.email ?? access.email
  const email =
    raw === undefined
      ? 'account-' +
        sha(cfg.issuer + '\n' + id.sub)
          .slice(0, 20)
          .toLowerCase() +
        '@local.invalid'
      : z.string().trim().email().max(254).parse(raw).toLowerCase()
  const name = [id.name, id.preferred_username, id.given_name].find((v) => typeof v === 'string' && v.trim())
  return {
    issuer: cfg.issuer,
    subject: id.sub,
    email,
    name: typeof name === 'string' ? name.trim().slice(0, 128) : email.split('@')[0]!,
  }
}

export function oidcRoutes(
  app: FastifyInstance,
  cfg: OidcConfig,
  store: Store,
  issue: (user: User) => Promise<string>,
  setWeb: (reply: import('fastify').FastifyReply, token: string) => void,
  revoke: (token: string) => Promise<void>,
  session: string,
) {
  const flows = singleUse<Flow>(10 * 60 * 1000)
  const codes = singleUse<Code>(60_000)
  let cached: ReturnType<typeof discover> | undefined
  const provider = () =>
    (cached ??= discover(cfg).catch((err) => {
      cached = undefined
      throw err
    }))
  const cb = '/api/auth/oidc/callback'
  const nativeRedirect = (state: string, value: { error: string } | { code: string }) =>
    'jotfinch://auth/callback?' + new URLSearchParams({ state, ...value }).toString()

  type Bound = { binding: string; native?: Native }
  const choices = singleUse<Bound>(600_000)
  const logouts = singleUse<Bound>(600_000)
  const secure = cfg.redirectUri.startsWith('https:')
  const choose = '/api/auth/oidc/choose'
  const signedOut = '/api/auth/oidc/signed-out'
  function bind(
    reply: FastifyReply,
    pool: ReturnType<typeof singleUse<Bound>>,
    path: string,
    native?: Native,
  ) {
    const cookie = random()
    const state = pool.issue({ binding: sha(cookie), native })
    reply.setCookie('jf_flow_' + state, cookie, {
      path,
      secure,
      httpOnly: true,
      sameSite: 'lax',
      maxAge: 600,
    })
    return state
  }
  function resolve(
    req: FastifyRequest,
    reply: FastifyReply,
    pool: ReturnType<typeof singleUse<Bound>>,
    path: string,
    state: string,
  ) {
    const flow = pool.take(state)
    const name = 'jf_flow_' + state
    const cookie = req.cookies[name]
    reply.clearCookie(name, { path })
    if (flow && cookie && same(flow.binding, sha(cookie))) return flow
  }
  function unavailable(reply: FastifyReply, device?: Native) {
    return reply.redirect(
      device ? nativeRedirect(device.state, { error: 'unavailable' }) : '/?auth=unavailable',
      303,
    )
  }
  async function begin(reply: FastifyReply, device?: Native, force = false) {
    try {
      const p = await provider()
      const binding = random()
      const flow = { nonce: random(), verifier: random(), binding: sha(binding), native: device }
      const state = flows.issue(flow)
      reply.setCookie('jf_flow_' + state, binding, {
        httpOnly: true,
        secure,
        sameSite: 'lax',
        maxAge: 600,
        path: cb,
      })
      const url = new URL(p.authorization_endpoint)
      url.search = new URLSearchParams({
        response_type: 'code',
        client_id: cfg.clientId,
        redirect_uri: cfg.redirectUri,
        scope: 'openid profile email',
        nonce: flow.nonce,
        state,
        code_challenge: sha(flow.verifier),
        code_challenge_method: 'S256',
        ...(force ? { prompt: 'login' } : {}),
      }).toString()
      return reply.redirect(url.href, 303)
    } catch {
      return unavailable(reply, device)
    }
  }
  app.get('/api/auth/oidc/start', async (req, reply) => {
    const query = z
      .object({
        client: client.optional(),
        challenge: key.optional(),
        state: z.string().optional(),
        switch: z.literal('1').optional(),
      })
      .strict()
      .parse(req.query)
    const device = query.client ? native.parse(query) : undefined
    if (!query.switch || device?.client === 'mac') return begin(reply, device, !!query.switch)
    const state = bind(reply, choices, choose, device)
    return reply
      .type('text/html; charset=utf-8')
      .header(
        'Content-Security-Policy',
        "default-src 'none'; style-src 'unsafe-inline'; img-src 'self'; frame-ancestors 'none'; base-uri 'none'",
      )
      .header('X-Frame-Options', 'DENY')
      .header('Referrer-Policy', 'same-origin')
      .send(choicePage(state))
  })
  app.addContentTypeParser(
    'application/x-www-form-urlencoded',
    { parseAs: 'string', bodyLimit: 1024 },
    (_req, body, done) => {
      done(null, Object.fromEntries(new URLSearchParams(String(body))))
    },
  )
  app.post(choose, async (req, reply) => {
    const { state, choice } = z
      .object({ state: key, choice: z.enum(['keep', 'end']) })
      .strict()
      .parse(req.body)
    const flow = resolve(req, reply, choices, choose, state)
    if (!flow) return reply.redirect('/?auth=failed', 303)
    if (choice === 'keep') return begin(reply, flow.native)
    try {
      const { end_session_endpoint } = await provider()
      if (!end_session_endpoint) return unavailable(reply, flow.native)
      const target = new URL(end_session_endpoint)
      target.search = new URLSearchParams({
        client_id: cfg.clientId,
        post_logout_redirect_uri: new URL(signedOut, cfg.redirectUri).href,
        state: bind(reply, logouts, signedOut, flow.native),
      }).toString()
      return reply.redirect(target.href, 303)
    } catch {
      return unavailable(reply, flow.native)
    }
  })
  app.get(signedOut, async (req, reply) => {
    const query = z.object({ state: key }).safeParse(req.query)
    const flow = query.success && resolve(req, reply, logouts, signedOut, query.data.state)
    if (!flow) return reply.redirect('/?auth=failed')
    return begin(reply, flow.native)
  })
  app.get('/api/auth/oidc/callback', async (req, reply) => {
    const query = z
      .object({
        state: key,
        code: z.string().min(1).max(4096).optional(),
        iss: z.string().optional(),
        error: z.string().optional(),
      })
      .safeParse(req.query)
    if (!query.success) return reply.redirect('/?auth=failed')
    const { state, code, iss, error } = query.data
    const flow = flows.take(state)
    const cookieName = 'jf_flow_' + state
    const binding = req.cookies[cookieName]
    reply.clearCookie(cookieName, { path: cb })
    if (!flow || !binding || !same(flow.binding, sha(binding))) return reply.redirect('/?auth=failed')
    try {
      if (error || !code || (iss && iss !== cfg.issuer)) throw Error('denied')
      const user = await store.account(await identity(cfg, await provider(), flow, code))
      if (flow.native) {
        const ticket = codes.issue({ user, native: flow.native })
        const link = nativeRedirect(flow.native.state, { code: ticket })
        // Huawei Browser may drop a custom-scheme redirect at the end of an
        // account switch. Offer the same short-lived link as a user gesture.
        if (flow.native.client === 'android' && /\bOpenHarmony\b/i.test(req.headers['user-agent'] ?? '')) {
          const nonce = random()
          return reply
            .type('text/html; charset=utf-8')
            .header('Referrer-Policy', 'no-referrer')
            .header('X-Frame-Options', 'DENY')
            .header(
              'Content-Security-Policy',
              `default-src 'none'; script-src 'nonce-${nonce}'; style-src 'unsafe-inline'; img-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'`,
            )
            .send(returnPage(link, nonce))
        }
        return reply.redirect(link)
      }
      const prior = req.cookies[session]
      if (prior) await revoke(prior)
      setWeb(reply, await issue(user))
      return reply.redirect('/?auth=success')
    } catch {
      return reply.redirect(
        flow.native ? nativeRedirect(flow.native.state, { error: 'login_failed' }) : '/?auth=failed',
      )
    }
  })
  app.post('/api/auth/native-exchange', async (req) => {
    const {
      code,
      client: platform,
      verifier,
    } = z
      .object({ code: key, client, verifier: z.string().regex(/^[a-zA-Z0-9._~-]{43,128}$/) })
      .strict()
      .parse(req.body)
    const item = codes.take(code)
    if (!item || item.native.client !== platform || !same(item.native.challenge, sha(verifier)))
      throw new ApiError(401, 'invalid_exchange')
    return { token: await issue(item.user), user: item.user }
  })
}
