import { randomBytes } from 'node:crypto'
import { GetObjectCommand, PutObjectCommand, S3Client } from '@aws-sdk/client-s3'
import type { FastifyInstance, FastifyRequest } from 'fastify'
import { z } from 'zod'
import { ApiError, id } from './model.js'
import type { Config, S3 } from './config.js'
import { legacy, type Store } from './store.js'
import { originOf } from './auth.js'

const limit = 10 * 1024 * 1024
const types = ['image/png', 'image/jpeg', 'image/webp'] as const
const upload = z.object({ id, contentType: z.enum(types), size: z.number().int().positive().max(limit) })
type Meta = z.infer<typeof upload>
export interface Storage {
  put(meta: Meta, bytes: Buffer): Promise<void>
  get(file: string): Promise<{ bytes: Buffer; type: string }>
  close(): void
}

function matches(type: string, b: Buffer) {
  if (type === 'image/png') return b.subarray(0, 8).equals(Buffer.from('89504e470d0a1a0a', 'hex'))
  if (type === 'image/jpeg') return b[0] === 255 && b[1] === 216 && b[2] === 255
  if (type === 'image/webp')
    return b.toString('ascii', 0, 4) === 'RIFF' && b.toString('ascii', 8, 12) === 'WEBP'
  return false
}

export const objectKey = (id: string) => 'attachments/' + id

export function bucket(conf: S3): Storage {
  const { endpoint, region, accessKeyId, secretAccessKey } = conf
  const client = new S3Client({
    endpoint,
    region,
    forcePathStyle: true,
    credentials: { accessKeyId, secretAccessKey },
  })
  const address = (file: string) => ({ Bucket: conf.bucket, Key: objectKey(file) })
  return {
    async get(file) {
      const result = await client.send(new GetObjectCommand(address(file)))
      if (!result.Body || !result.ContentLength || result.ContentLength > limit) {
        if (result.Body && 'destroy' in result.Body) result.Body.destroy()
        throw new ApiError(422, 'invalid_image')
      }
      return { bytes: Buffer.from(await result.Body.transformToByteArray()), type: result.ContentType || '' }
    },
    async put(meta, bytes) {
      try {
        await client.send(
          new PutObjectCommand({
            ...address(meta.id),
            Body: bytes,
            ContentType: meta.contentType,
            IfNoneMatch: '*',
          }),
        )
      } catch (error) {
        if ((error as { $metadata?: { httpStatusCode?: number } }).$metadata?.httpStatusCode !== 412)
          throw error
        const prior = await this.get(meta.id)
        if (!prior.bytes.equals(bytes)) throw new ApiError(409, 'attachment_exists')
      }
    },
    close() {
      client.destroy()
    },
  }
}

// Opaque, short-lived same-origin URLs work with S3 servers that do not allow browser CORS.
export function attachments(app: FastifyInstance, cfg: Config, sessions: Store, store?: Storage) {
  const tickets = new Map<
    string,
    { method: string; file: string; meta?: Meta; until: number; owner: string; hash: string; web: boolean }
  >()
  function sign(req: FastifyRequest, file: string, meta?: Meta) {
    if (!store) throw new ApiError(503, 'attachments_disabled')
    const ticket = randomBytes(32).toString('base64url')
    while (tickets.size >= 4096) tickets.delete(tickets.keys().next().value!)
    const owner = req.user.id
    const scoped = owner === legacy.id ? file : owner + '/' + file
    tickets.set(ticket, {
      file: scoped,
      method: meta ? 'PUT' : 'GET',
      meta: meta ? { ...meta, id: scoped } : undefined,
      until: Date.now() + 5 * 60 * 1000,
      owner,
      hash: req.authHash,
      web: req.byCookie,
    })
    return { url: originOf(req, cfg) + '/api/media/' + ticket }
  }
  app.addHook('onClose', async () => {
    store?.close()
  })
  app.post('/api/attachments', async (req) => {
    const meta = upload.parse(req.body)
    return sign(req, meta.id, meta)
  })
  app.get<{ Params: { id: string } }>('/api/attachments/:id', async (req) =>
    sign(req, id.parse(req.params.id)),
  )
  app.addContentTypeParser([...types], { parseAs: 'buffer', bodyLimit: limit }, (_, body, done) =>
    done(null, body),
  )
  app.route<{ Params: { ticket: string } }>({
    method: ['GET', 'PUT'],
    url: '/api/media/:ticket',
    bodyLimit: limit,
    async handler(req, reply) {
      const record = tickets.get(req.params.ticket)
      if (!record || record.method !== req.method || record.until < Date.now() || !store)
        throw new ApiError(403, 'invalid_ticket')
      if (
        (req.user && req.user.id !== record.owner) ||
        (record.web && req.authHash !== record.hash) ||
        (record.hash && !(await sessions.session(record.hash)))
      )
        throw new ApiError(403, 'invalid_ticket')
      try {
        if (record.meta) {
          const bytes = req.body
          const { contentType, size } = record.meta
          if (
            req.headers['content-type'] !== contentType ||
            !Buffer.isBuffer(bytes) ||
            bytes.length !== size ||
            !matches(contentType, bytes)
          )
            throw new ApiError(400, 'invalid_image')
          await store.put(record.meta, bytes)
          return { ok: true }
        }
        const { bytes, type } = await store.get(record.file)
        if (!matches(type, bytes)) throw new ApiError(422, 'invalid_image')
        return reply.type(type).send(bytes)
      } catch (err) {
        if (err instanceof ApiError) throw err
        if ((err as Error).name === 'NoSuchKey') throw new ApiError(404, 'attachment_missing')
        throw new ApiError(502, 'attachment_unavailable')
      }
    },
  })
}
