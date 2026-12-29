import type { FastifyInstance } from 'fastify'
import type { Store } from './store.js'

// Fixed buckets and labels only. Do not record a URL, query, account,
// request body, authorization header, ticket or callback parameters.
const bounds = [1, 5, 10, 25, 50, 100, 250, 500, 1000, 2500, 5000, 15000, Infinity]

export function observe(app: FastifyInstance, store: Store, connected: () => number) {
  const latency = bounds.map(() => 0)
  let requests = 0
  let errors = 0
  let tooLarge = 0
  let largestPage = 0
  let mediaBytesIn = 0
  let waiting = 0
  app.addHook('onResponse', async (req, reply) => {
    const route = req.routeOptions.url
    if (!route?.startsWith('/api/') || route === '/api/events') return
    const ms = Math.ceil(reply.elapsedTime)
    const status = reply.statusCode
    const bytes = Number(reply.getHeader('content-length')) || 0
    const endpoint = route === '/api/notes' ? 'write' : route === '/api/changes' ? 'pull' :
      route === '/api/media/:ticket' ? 'media' : 'other'
    if (status >= 500 || status === 413 || ms >= 1000) {
      console.warn(JSON.stringify({ type: 'api_warning', endpoint, status, ms, bytes }))
    }
    requests++
    const bucket = bounds.findIndex((limit) => ms <= limit)
    latency[bucket] = (latency[bucket] ?? 0) + 1
    if (status >= 500) errors++
    if (status === 413) tooLarge++
    if (endpoint === 'pull') largestPage = Math.max(largestPage, bytes)
    if (endpoint === 'media' && req.method === 'PUT' && status === 200 && Buffer.isBuffer(req.body)) {
      mediaBytesIn += req.body.length
    }
    waiting = Math.max(waiting, store.waiting?.() ?? 0)
  })
  const minute = setInterval(() => {
    if (!requests) return
    let cumulative = 0
    const p95 = bounds.find((_, i) => (cumulative += latency[i]!) >= requests * 0.95)
    console.log(JSON.stringify({
      type: 'api_minute', requests, errors, tooLarge, largestPage, mediaBytesIn,
      p95MsUpperBound: p95 === Infinity ? '>15000' : p95, peakWaitingSample: waiting, streams: connected(),
    }))
    latency.fill(0)
    requests = errors = tooLarge = largestPage = mediaBytesIn = waiting = 0
  }, 60_000)
  const report = async () => {
    if (!store.volume) return
    try {
      console.log(JSON.stringify({ type: 'database_bytes', ...(await store.volume()) }))
    } catch {
      console.warn('Database size sample unavailable')
    }
  }
  const hourly = setInterval(() => void report(), 3600_000)
  app.addHook('onListen', report)
  app.addHook('onClose', async () => {
    clearInterval(minute)
    clearInterval(hourly)
  })
}
