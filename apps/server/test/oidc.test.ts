import { test } from 'node:test'
import assert from 'node:assert/strict'
import { createHash } from 'node:crypto'
import { createServer } from 'node:http'
import { once } from 'node:events'
import { generateKeyPair, exportJWK, SignJWT } from 'jose'
import { buildApp } from '../src/app.js'
import { configuration } from '../src/config.js'
import { random } from '../src/oidc.js'

const sha = (value: string) => createHash('sha256').update(value).digest('base64url')

test('OIDC binds callback, client choice, claims and native code to a single login', async (t) => {
  const primary = random()
  const { privateKey, publicKey } = await generateKeyPair('RS256')
  const key = { ...(await exportJWK(publicKey)), kid: 'test', alg: 'RS256', use: 'sig' }
  const transactions = new Map<string, URLSearchParams>()
  let bad = ''
  let issuer = ''
  const server = createServer(async (req, res) => {
    res.setHeader('content-type', 'application/json')
    if (req.url === '/realm/.well-known/openid-configuration')
      return res.end(
        JSON.stringify({
          issuer,
          authorization_endpoint: issuer + '/authorize',
          token_endpoint: issuer + '/token',
          jwks_uri: issuer + '/jwks',
          end_session_endpoint: issuer + '/logout',
        }),
      )
    if (req.url === '/realm/jwks') return res.end(JSON.stringify({ keys: [key] }))
    if (req.url !== '/realm/token' || req.method !== 'POST') {
      res.statusCode = 404
      return res.end()
    }
    let raw = ''
    for await (const chunk of req) raw += chunk
    const body = new URLSearchParams(raw)
    const request = transactions.get(body.get('code')!)
    const id = request?.get('client_id')
    if (
      !id ||
      body.get('client_id') !== id ||
      body.get('client_secret') !== primary ||
      request?.get('code_challenge') !== sha(body.get('code_verifier')!) ||
      request?.get('redirect_uri') !== body.get('redirect_uri')
    ) {
      res.statusCode = 401
      return res.end()
    }
    const sign = (claims: Record<string, unknown>, aud: string) =>
      new SignJWT({ sub: 'user', azp: id, ...claims })
        .setProtectedHeader({ alg: 'RS256', kid: 'test' })
        .setIssuer(issuer)
        .setAudience(aud)
        .setIssuedAt()
        .setExpirationTime('2m')
        .sign(privateKey)
    const id_token = await sign(
      { nonce: bad === 'nonce' ? 'wrong' : request?.get('nonce') },
      bad === 'client' ? 'wrong' : id,
    )
    const access_token = await sign(
      { azp: bad === 'azp' ? 'wrong' : id, sub: bad === 'subject' ? 'wrong' : 'user' },
      bad === 'api' ? 'wrong' : 'api',
    )
    res.end(JSON.stringify({ id_token, access_token }))
  })
  server.listen(0, '127.0.0.1')
  await once(server, 'listening')
  t.after(() => server.close())
  const addr = server.address()
  assert.ok(addr && typeof addr === 'object')
  issuer = 'http://127.0.0.1:' + addr.port + '/realm'
  const app = await buildApp(
    configuration({
      SQLITE_PATH: ':memory:',
      PUBLIC_ORIGIN: 'http://localhost:3031',
      OIDC_ISSUER: issuer,
      OIDC_CLIENT_ID: 'regular',
      OIDC_CLIENT_SECRET: primary,
      OIDC_AUDIENCE: 'api',
      OIDC_REDIRECT_URI: 'http://localhost:3031/api/auth/oidc/callback',
      SESSION_SECRET: random(),
    }),
  )
  t.after(() => app.close())
  const start = async (query = '') => {
    const response = await app.inject('/api/auth/oidc/start' + query)
    assert.equal(response.statusCode, 303)
    const url = new URL(response.headers.location!)
    const params = url.searchParams
    assert.equal(params.get('client_id'), 'regular')
    assert.equal(params.get('prompt'), query.includes('switch=1') ? 'login' : null)
    assert.equal(params.get('code_challenge_method'), 'S256')
    const code = random()
    transactions.set(code, params)
    return {
      url: '/api/auth/oidc/callback?state=' + params.get('state') + '&code=' + code,
      cookies: Object.fromEntries(response.cookies.map((c) => [c.name, c.value])),
    }
  }
  const miss = await start()
  assert.equal((await app.inject(miss.url)).headers.location, '/?auth=failed')
  const initial = await start()
  const login = await app.inject(initial)
  assert.equal(login.headers.location, '/?auth=success')
  assert.equal((await app.inject(initial)).headers.location, '/?auth=failed')
  const session = login.cookies.find((c) => c.name === 'jotfinch_session')
  assert.ok(session?.httpOnly)
  const me = async () =>
    (await app.inject({ url: '/api/auth/me', cookies: { jotfinch_session: session.value } })).json().user.id
  const user = await me()
  assert.ok(user)
  for (bad of ['nonce', 'client', 'azp', 'subject', 'api']) {
    assert.equal((await app.inject(await start())).headers.location, '/?auth=failed', bad)
  }
  bad = ''
  const state = random(),
    verifier = random()
  const flow = await start('?client=mac&switch=1&state=' + state + '&challenge=' + sha(verifier))
  const callback = await app.inject({
    ...flow,
    cookies: { ...flow.cookies, jotfinch_session: session.value },
  })
  assert.equal(
    callback.cookies.some((c) => c.name === 'jotfinch_session'),
    false,
  )
  const redirect = new URL(callback.headers.location!)
  assert.equal(redirect.protocol, 'jotfinch:')
  assert.equal(redirect.searchParams.get('state'), state)
  assert.equal(redirect.searchParams.has('token'), false)
  const exchange = () =>
    app.inject({
      method: 'POST',
      url: '/api/auth/native-exchange',
      payload: { client: 'mac', code: redirect.searchParams.get('code'), verifier },
    })
  const result = await exchange()
  assert.equal(result.json().user.id, user)
  assert.equal((await exchange()).statusCode, 401)
  assert.equal(await me(), user)
  // Only OpenHarmony's mobile flow needs a visible fallback after browser redirects.
  const mobile = '?client=android&state=' + state + '&challenge=' + sha(verifier)
  const harmony = await app.inject({
    ...(await start(mobile)),
    headers: { 'user-agent': 'Mozilla/5.0 (Tablet; OpenHarmony 6.1) HuaweiBrowser' },
  })
  assert.equal(harmony.statusCode, 200)
  assert.equal(harmony.headers.location, undefined)
  assert.equal(harmony.headers['cache-control'], 'no-store')
  assert.equal(harmony.headers['referrer-policy'], 'no-referrer')
  const nonce = harmony.body.match(/<script nonce="([a-zA-Z0-9_-]{43})">/)?.[1]
  assert.ok(nonce)
  assert.ok(String(harmony.headers['content-security-policy']).includes(`script-src 'nonce-${nonce}'`))
  const href = harmony.body.match(/<a id="open" href="([^"]+)">返回 Jotfinch<\/a>/)?.[1]
  assert.ok(href)
  const link = new URL(href.replaceAll('&amp;', '&'))
  assert.equal(link.protocol + '//' + link.host + link.pathname, 'jotfinch://auth/callback')
  assert.deepEqual([...link.searchParams.keys()], ['state', 'code'])
  assert.equal(link.searchParams.get('state'), state)
  assert.ok(!harmony.body.includes(verifier))
  const handoff = () =>
    app.inject({
      method: 'POST',
      url: '/api/auth/native-exchange',
      payload: { client: 'android', code: link.searchParams.get('code'), verifier },
    })
  assert.equal((await handoff()).json().user.id, user)
  assert.equal((await handoff()).statusCode, 401)
  const android = await app.inject({
    ...(await start(mobile)),
    headers: { 'user-agent': 'Mozilla/5.0 (Linux; Android 14) HuaweiBrowser' },
  })
  assert.equal(android.statusCode, 302)
  assert.ok(android.headers.location?.startsWith('jotfinch://auth/callback?'))
  const choose = async (choice: 'keep' | 'end') => {
    const form = await app.inject(
      '/api/auth/oidc/start?client=android&switch=1&state=' + state + '&challenge=' + sha(verifier),
    )
    assert.equal(form.statusCode, 200)
    assert.equal(form.headers['referrer-policy'], 'same-origin')
    assert.match(form.body, /继续使用当前统一账号/)
    assert.match(form.body, /退出 Aimo 并切换/)
    assert.equal(form.cookies[0]?.httpOnly, true)
    assert.equal(form.cookies[0]?.sameSite, 'Lax')
    const current = form.body.match(/name="state" value="([a-zA-Z0-9_-]{43})"/)![1]
    const submit = () =>
      app.inject({
        method: 'POST',
        url: '/api/auth/oidc/choose',
        cookies: Object.fromEntries(form.cookies.map((c) => [c.name, c.value])),
        headers: { 'content-type': 'application/x-www-form-urlencoded' },
        payload: 'choice=' + choice + '&state=' + current,
      })
    const redirect = await submit()
    assert.equal(redirect.statusCode, 303)
    assert.equal((await submit()).headers.location, '/?auth=failed')
    return redirect
  }
  assert.equal(new URL((await choose('keep')).headers.location!).pathname, '/realm/authorize')
  const end = await choose('end')
  const out = new URL(end.headers.location!)
  assert.equal(out.href.startsWith(issuer + '/logout?'), true)
  assert.equal(out.searchParams.get('client_id'), 'regular')
  assert.equal(
    out.searchParams.get('post_logout_redirect_uri'),
    'http://localhost:3031/api/auth/oidc/signed-out',
  )
  const url = '/api/auth/oidc/signed-out?state=' + out.searchParams.get('state')
  const cookies = Object.fromEntries(end.cookies.map((c) => [c.name, c.value]))
  const auth = await app.inject({ url, cookies })
  const params = new URL(auth.headers.location!).searchParams
  assert.equal((await app.inject({ url, cookies })).headers.location, '/?auth=failed')
  const unbound = await choose('end')
  const logoutState = new URL(unbound.headers.location!).searchParams.get('state')
  assert.equal(
    (await app.inject('/api/auth/oidc/signed-out?state=' + logoutState)).headers.location,
    '/?auth=failed',
  )
  const code = random()
  transactions.set(code, params)
  const final = await app.inject({
    url: '/api/auth/oidc/callback?state=' + params.get('state') + '&code=' + code,
    cookies: Object.fromEntries(auth.cookies.map((c) => [c.name, c.value])),
  })
  const back = new URL(final.headers.location!)
  assert.equal(back.searchParams.get('state'), state)
  const exchanged = await app.inject({
    method: 'POST',
    url: '/api/auth/native-exchange',
    payload: { client: 'android', verifier, code: back.searchParams.get('code') },
  })
  assert.equal(exchanged.json().user.id, user)
  assert.equal(await me(), user)
})
