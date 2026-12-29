import { existsSync } from 'node:fs'
import { resolve } from 'node:path'
import { fileURLToPath } from 'node:url'
import Fastify from 'fastify'
import fastifyStatic from '@fastify/static'
import { z } from 'zod'
import { setupAuth } from './auth.js'
import { ApiError, id, integer, request, maxNoteBytes } from './model.js'
import { attachments, bucket, type Storage } from './attachments.js'
import { postgres } from './postgres.js'
import { sqlite, type Store } from './store.js'
import type { Config } from './config.js'
import { observe } from './observe.js'

export async function buildApp(cfg: Config, db?: Store, storage?: Storage) {
  const app = Fastify({ bodyLimit: 4 * 1024 * 1024, logger: false, requestTimeout: 60_000 })
  const store = db ?? (cfg.databaseUrl ? await postgres(cfg.databaseUrl) : sqlite(cfg.sqlite))
  const listeners = new Map<() => void, { hash: string; owner: string; emit: (cursor: number) => void }>()
  observe(app, store, () => listeners.size)
  app.setErrorHandler((err, _, reply) => {
    if (err instanceof ApiError) return reply.code(err.status).send({ error: err.message })
    const status = err instanceof z.ZodError ? 400 : Number((err as { statusCode?: number }).statusCode)
    if (status >= 400 && status < 500) return reply.code(status).send({ error: 'invalid_request' })
    return reply.code(500).send({ error: 'internal_error' })
  })
  app.addHook('onClose', async () => store.close())
  await setupAuth(app, cfg, store, (hash) => {
    for (const [close, listener] of listeners) if (listener.hash === hash) close()
  })
  app.get('/health', async () => ({ ok: true }))
  app.get('/ready', async (_, reply) => {
    try {
      await store.cursor()
      return { ok: true }
    } catch {
      return reply.code(503).send({ ok: false })
    }
  })

  // Optional for old clients. The mark proves that the database still has
  // the history used by this installation, even after a cursor was reused.
  async function verified(owner: string, header: string | string[] | undefined, since?: number) {
    if (header === undefined) return true
    const [, position, mark] = typeof header === 'string' ? /^(\d+):([^:]*)$/.exec(header) ?? [] : []
    if (!position) throw new ApiError(400, 'invalid_checkpoint')
    const cursor = integer.parse(Number(position))
    if (since !== undefined && since !== cursor) throw new ApiError(400, 'invalid_checkpoint')
    if (!cursor) return !mark
    return !!mark && id.parse(mark) === (await store.checkpoint(owner, cursor))
  }

  app.get('/api/changes', async (req) => {
    const query = z.object({ since: z.string().regex(/^\d+$/).default('0') }).parse(req.query)
    const since = integer.parse(Number(query.since))
    const header = req.headers['x-jotfinch-sync']
    const owner = req.user.id
    const reset = !(await verified(owner, header, since))
    const start = reset ? 0 : since
    const rows = await store.page(start, owner)
    const cursor = rows.at(-1)?.cursor ?? start
    let checkpoint = ''
    if (header !== undefined && cursor) {
      const issued = cursor === start ? String(header).split(':')[1] : await store.checkpoint(owner, cursor, true)
      if (!issued) throw new ApiError(503, 'checkpoint_unavailable')
      checkpoint = issued
    }
    return {
      cursor,
      notes: rows.map((row) => row.note),
      more: rows.at(-1)?.more ?? false,
      ...(header === undefined ? {} : { checkpoint, reset }),
    }
  })
  // Legacy clients send both full documents. Keep the individual note limit
  // independent of transport overhead and the size of the common ancestor.
  app.post('/api/notes', { bodyLimit: 2 * maxNoteBytes + 64 * 1024 }, async (req, reply) => {
    if (!(await verified(req.user.id, req.headers['x-jotfinch-sync'])))
      throw new ApiError(412, 'sync_reset')
    const { outcome, changed } = await store.save(request.parse(req.body), req.user.id)
    if (outcome.error) return reply.code(409).send(outcome)
    if (changed)
      for (const listener of listeners.values()) if (listener.owner === req.user.id) listener.emit(changed)
    return outcome
  })

  app.addHook('preClose', async () => {
    for (const stop of listeners.keys()) stop()
  })
  app.get('/api/events', async (req, reply) => {
    const owner = req.user.id
    const res = reply.raw
    const head = await store.cursor(owner)
    reply.hijack()
    res.writeHead(200, {
      'Content-Type': 'text/event-stream',
      'Cache-Control': 'no-store',
      'X-Accel-Buffering': 'no',
    })
    let last = -1
    function emit(cursor: number) {
      if (cursor <= last || res.destroyed) return
      last = cursor
      if (!res.write('data: ' + JSON.stringify({ cursor }) + '\n\n')) stop()
    }
    function stop() {
      clearInterval(timer)
      listeners.delete(stop)
      res.end()
    }
    const timer = setInterval(() => {
      res.write(': heartbeat\n\n')
      void (async () => {
        if (req.authHash && !(await store.session(req.authHash))) return stop()
        emit(await store.cursor(owner))
      })().catch(stop)
    }, 20_000)
    listeners.set(stop, { hash: req.authHash, owner, emit })
    res.once('close', stop)
    emit(head)
  })
  attachments(app, cfg, store, storage ?? (cfg.s3 ? bucket(cfg.s3) : undefined))
  const root = resolve(cfg.webRoot || fileURLToPath(new URL('../../web/dist/', import.meta.url)))
  if (existsSync(resolve(root, 'index.html'))) {
    await app.register(fastifyStatic, {
      root,
      dotfiles: 'deny',
      setHeaders(res) {
        res.header('Cache-Control', 'no-cache')
      },
    })
    app.setNotFoundHandler((req, reply) => {
      if (req.method === 'GET' && !req.url.startsWith('/api/') && req.headers.accept?.includes('text/html')) {
        return reply.sendFile('index.html')
      }
      return reply.code(404).send({ error: 'not_found' })
    })
  }
  return app
}
