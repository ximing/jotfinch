self.addEventListener('install', (event) => {
  event.waitUntil(caches.open(cacheKey).then((cache) => cache.addAll(assets)))
})
self.addEventListener('activate', (event) => {
  event.waitUntil(
    (async () => {
      for (const name of await caches.keys())
        if (name.startsWith('jotfinch-') && name !== cacheKey) await caches.delete(name)
      await self.clients.claim()
    })(),
  )
})
self.addEventListener('fetch', (event) => {
  const url = new URL(event.request.url)
  if (event.request.method !== 'GET' || url.origin !== location.origin || url.pathname.startsWith('/api/'))
    return
  // Standalone documents must not be replaced by the editor shell.
  if (url.pathname === '/harmony-privacy.html') return
  const key = event.request.mode === 'navigate' ? '/index.html' : url.pathname
  if (assets.includes(key))
    event.respondWith(
      caches.open(cacheKey).then(async (cache) => (await cache.match(key)) || fetch(event.request)),
    )
})
