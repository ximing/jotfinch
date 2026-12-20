import { test } from 'node:test'
import assert from 'node:assert/strict'
import { randomUUID } from 'node:crypto'
import { identify, leaveAccount, signIn, spaceKey } from '../src/accounts'

const values = new Map<string, string>()
const user = { id: randomUUID(), name: 'reader', email: 'reader@example.org' }
const browser = { onLine: true }
let redirected = ''
Object.defineProperty(globalThis, 'navigator', { value: browser })
Object.defineProperty(globalThis, 'window', { value: { addEventListener() {} } })
Object.defineProperty(globalThis, 'location', {
  value: { href: 'https://notes.example.org/', assign: (s: string) => (redirected = s) },
})
Object.defineProperty(globalThis, 'localStorage', {
  value: {
    getItem: (key: string) => values.get(key) ?? null,
    removeItem: (key: string) => values.delete(key),
    setItem: (key: string, value: string) => values.set(key, value),
  },
})

test('offline account survives reload, but never reappears after logout', async (t) => {
  const calls: string[] = []
  t.mock.method(globalThis, 'fetch', async (path: string, init: RequestInit) => {
    calls.push(path)
    if (path.endsWith('/logout')) {
      assert.equal(new Headers(init.headers).get('X-Jotfinch-User'), user.id)
      return Response.json({ ok: true })
    }
    return Response.json({ user })
  })
  assert.deepEqual(await identify(), user)
  browser.onLine = false
  assert.deepEqual(await identify(), user)
  await leaveAccount(user.id)
  assert.equal(await identify(), undefined)
  await assert.rejects(signIn())
  assert.equal(redirected, '')
  browser.onLine = true
  await signIn()
  assert.equal(redirected, '/api/auth/oidc/start?switch=1')
  assert.deepEqual(calls, ['/api/auth/me', '/api/auth/logout'])
})

test('different accounts and unbound local notes use distinct UI preferences', () => {
  const personal = spaceKey(user, 'folders')
  assert.notEqual(personal, spaceKey({ ...user, id: randomUUID() }, 'folders'))
  assert.notEqual(personal, spaceKey(undefined, 'folders'))
})

test('server 401 drops cached identity without removing offline data', async (t) => {
  values.set('jotfinch.account', JSON.stringify(user))
  values.set(spaceKey(user, 'folders'), '["旅行"]')
  t.mock.method(globalThis, 'fetch', async () => new Response(null, { status: 401 }))
  assert.equal(await identify(), undefined)
  assert.equal(values.has('jotfinch.account'), false)
  assert.equal(values.get(spaceKey(user, 'folders')), '["旅行"]')
})
