import type { Row } from './model'

import { keepVersions, type Snapshot } from './history'

export type StoredImage = { id: string; body: Blob }
type ImageRecord = StoredImage & { pending: boolean }
const versionKey = (id: string) => 'history:' + id
function value<T>(req: IDBRequest<T>) {
  return new Promise<T>((resolve, reject) => {
    req.onsuccess = () => resolve(req.result)
    req.onerror = () => reject(req.error)
  })
}
function done(tx: IDBTransaction) {
  return new Promise<void>((resolve, reject) => {
    tx.oncomplete = () => resolve()
    tx.onabort = () => reject(tx.error ?? Error('storage'))
  })
}
export async function openDB(owner?: string) {
  const req = indexedDB.open(owner ? 'jotfinch.account.' + owner : 'jotfinch', 1)
  req.onupgradeneeded = () => {
    const db = req.result
    db.createObjectStore('notes', { keyPath: 'note.id' })
    db.createObjectStore('meta')
    const imgs = db.createObjectStore('images', { keyPath: 'id' })
    imgs.createIndex('outbox', 'upload')
  }
  const db = await value(req)
  db.onversionchange = () => db.close()
  const read = (name: string) => db.transaction(name).objectStore(name)
  return {
    async flush() {
      await done(db.transaction(['notes', 'meta', 'images'], 'readwrite'))
    },
    async initial() {
      const [rows, cursor] = await Promise.all([
        value<Row[]>(read('notes').getAll()),
        value<number>(read('meta').get('cursor')),
      ])
      return { rows, cursor: cursor ?? 0 }
    },
    async history(id: string): Promise<Snapshot[]> {
      return (await value<Snapshot[] | undefined>(read('meta').get(versionKey(id)))) ?? []
    },
    save(rows: Row[], cursor?: number, snapshots: Snapshot[] = [], images: StoredImage[] = []) {
      // Keep v1 readable by older PWA tabs. The note, original files, versions
      // and outbox are committed together even if the storage quota is hit.
      const stores = ['notes', 'meta']
      if (images.length) stores.push('images')
      const tx = db.transaction(stores, 'readwrite')
      const meta = tx.objectStore('meta')
      for (const entry of snapshots) {
        const key = versionKey(entry.note.id)
        const get = meta.get(key)
        get.onsuccess = () => meta.put([entry, ...(get.result ?? [])].slice(0, keepVersions), key)
      }
      for (const image of images) tx.objectStore('images').put({ ...image, pending: true, upload: 1 })
      for (const row of rows) tx.objectStore('notes').put(row)
      if (cursor !== undefined) tx.objectStore('meta').put(cursor, 'cursor')
      return done(tx)
    },
    image(record: ImageRecord) {
      const tx = db.transaction('images', 'readwrite')
      tx.objectStore('images').put({ ...record, upload: record.pending ? 1 : 0 })
      return done(tx)
    },
    getImage: (id: string) => value<ImageRecord | undefined>(read('images').get(id)),
    uploads: () => value<IDBValidKey[]>(read('images').index('outbox').getAllKeys(1)),
  }
}
export type Store = Awaited<ReturnType<typeof openDB>>
