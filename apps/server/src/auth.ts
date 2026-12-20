import { createHash, randomBytes, timingSafeEqual } from 'node:crypto'
import type { FastifyInstance, FastifyRequest } from 'fastify'
import cookie from '@fastify/cookie'
import { z } from 'zod'
import type { Config } from './config.js'
import { ApiError } from './model.js'

const session = 'jotfinch_session'
const ttl = 30 * 24 * 3600
const hash = (v: string) => createHash('sha256').update(v).digest()
export const originOf = (req: FastifyRequest, cfg: Config) =>
  cfg.origin || new URL(req.protocol + '://' + req.host).origin

export async function setupAuth(app: FastifyInstance, cfg: Config) {
  const secret = hash('cookie:' + cfg.key).toString('hex')
  const key = hash(cfg.key)
  const valid = (input: string) => timingSafeEqual(hash(input), key)
  await app.register(cookie, { secret })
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
    if (route === '/api/session' || route === '/api/media/:ticket') return
    const auth = req.headers.authorization
    if (auth?.startsWith('Bearer ') && valid(auth.slice(7))) return
    const value = req.cookies[session]
    if (value) {
      const opened = req.unsignCookie(value)
      if (opened.valid && Number(opened.value.split('.')[0]) > Date.now()) return
    }
    throw new ApiError(401, 'unauthorized')
  })
  app.post('/api/session', async (req, reply) => {
    const { key: provided } = z.object({ key: z.string().max(512) }).parse(req.body)
    if (!valid(provided)) throw new ApiError(401, 'unauthorized')
    const expires = Date.now() + ttl * 1000
    reply.setCookie(session, expires + '.' + randomBytes(16).toString('hex'), {
      path: '/api',
      httpOnly: true,
      secure: originOf(req, cfg).startsWith('https:'),
      sameSite: 'strict',
      maxAge: ttl,
      signed: true,
    })
    return { ok: true }
  })
  app.delete('/api/session', async (_, reply) => {
    reply.clearCookie(session, { path: '/api' })
    return { ok: true }
  })
}
