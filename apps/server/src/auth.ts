import { createHmac } from 'node:crypto'
import type { FastifyInstance, FastifyRequest, FastifyReply } from 'fastify'
import cookie from '@fastify/cookie'
import { z } from 'zod'
import type { Config } from './config.js'
import { ApiError } from './model.js'
import { oidcRoutes, random, same } from './oidc.js'
import { legacy, type Store, type User } from './store.js'

const session = 'jotfinch_session'
const ttl = 30 * 24 * 3600
export const originOf = (req: FastifyRequest, cfg: Config) =>
  cfg.origin || new URL(req.protocol + '://' + req.host).origin
declare module 'fastify' {
  interface FastifyRequest {
    user: User
    authHash: string
    byCookie: boolean
  }
}

export async function setupAuth(
  app: FastifyInstance,
  cfg: Config,
  store: Store,
  onRevoke: (hash: string) => void,
) {
  const secret = cfg.oidc?.sessionSecret || cfg.key
  if (!secret) throw Error('authentication is not configured')
  const hash = (s: string) => createHmac('sha256', secret).update(s).digest('hex')
  async function issue(user: User) {
    const token = random()
    await store.createSession(hash(token), user.id, Date.now() + ttl * 1000)
    return token
  }
  async function revoke(token: string) {
    const h = hash(token)
    await store.revoke(h)
    onRevoke(h)
  }
  function setWeb(reply: FastifyReply, token: string) {
    reply.setCookie(session, token, {
      path: '/api',
      httpOnly: true,
      secure: originOf(reply.request, cfg).startsWith('https:'),
      sameSite: 'strict',
      maxAge: ttl,
    })
  }
  await app.register(cookie)
  app.decorateRequest('user')
  app.decorateRequest('authHash', '')
  app.decorateRequest('byCookie', false)
  const openRoutes = new Set([
    '/api/auth/oidc/start',
    '/api/auth/oidc/choose',
    '/api/auth/oidc/signed-out',
    '/api/auth/oidc/callback',
    '/api/auth/oidc/status',
    '/api/auth/native-exchange',
    '/api/session',
  ])
  app.addHook('onRequest', async (req, reply) => {
    reply.header('X-Content-Type-Options', 'nosniff').header('Referrer-Policy', 'no-referrer')
    const route = req.routeOptions.url || ''
    if (!route.startsWith('/api/')) return
    reply.header('Cache-Control', 'no-store')
    if (
      req.headers.origin &&
      !['GET', 'HEAD'].includes(req.method) &&
      req.headers.origin !== originOf(req, cfg)
    )
      throw new ApiError(403, 'foreign_origin')
    if (openRoutes.has(route)) return
    const header = req.headers.authorization
    const token =
      header === undefined ? req.cookies[session] : header.startsWith('Bearer ') ? header.slice(7) : ''
    req.byCookie = header === undefined
    if (!cfg.oidc && cfg.key && !req.byCookie && token && same(token, cfg.key)) {
      req.user = legacy
      return
    }
    if (!token && route === '/api/media/:ticket' && header === undefined) return
    if (!token || token.length > 256) throw new ApiError(401, 'unauthorized')
    req.authHash = hash(token)
    const user = await store.session(req.authHash)
    if (!user || Boolean(cfg.oidc) === (user.id === legacy.id)) throw new ApiError(401, 'unauthorized')
    req.user = user
    const owner = req.headers['x-jotfinch-user'] ?? (req.query as { owner?: string }).owner
    if (owner !== undefined && owner !== user.id) throw new ApiError(401, 'session_changed')
  })
  app.get('/api/auth/oidc/status', async () => ({ enabled: !!cfg.oidc }))
  app.get('/api/auth/me', async (req) => ({ user: req.user }))
  app.post('/api/auth/logout', async (req, reply) => {
    if (req.authHash) {
      await store.revoke(req.authHash)
      onRevoke(req.authHash)
    }
    if (req.byCookie) reply.clearCookie(session, { path: '/api' })
    return { ok: true }
  })
  if (cfg.oidc) oidcRoutes(app, cfg.oidc, store, issue, setWeb, revoke, session)
  else {
    app.post('/api/session', async (req, reply) => {
      const { key } = z.object({ key: z.string().max(512) }).parse(req.body)
      if (!cfg.key || !same(key, cfg.key)) throw new ApiError(401, 'unauthorized')
      setWeb(reply, await issue(legacy))
      return { ok: true }
    })
    app.delete('/api/session', async (req, reply) => {
      const token = req.cookies[session]
      if (token) await revoke(token)
      reply.clearCookie(session, { path: '/api' })
      return { ok: true }
    })
  }
}
