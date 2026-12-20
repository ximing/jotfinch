export type User = { id: string; email: string; name: string }
const activeKey = 'jotfinch.account'
const logoutKey = 'jotfinch.pending-logout'
const switchKey = 'jotfinch.force-login'
const isAccount = (value: User | undefined) => value && /^[0-9a-f-]{36}$/.test(value.id)
export const spaceKey = (user: User | undefined, key: string) =>
  user ? 'account:' + user.id + ':' + key : key

async function revokePending() {
  const owner = localStorage.getItem(logoutKey)
  if (!owner) return
  if (!navigator.onLine) throw Error('offline')
  const result = await fetch('/api/auth/logout', {
    method: 'POST',
    headers: { 'X-Jotfinch-User': owner },
    signal: AbortSignal.timeout(8000),
  })
  if (!result.ok && result.status !== 401) throw Error('logout')
  localStorage.removeItem(logoutKey)
}

export async function identify(): Promise<User | undefined> {
  const cached = JSON.parse(localStorage.getItem(activeKey) || 'null') as User | undefined
  if (localStorage.getItem(logoutKey)) {
    try {
      await revokePending()
    } catch {
      window.addEventListener('online', () => void revokePending().catch(() => {}), { once: true })
    }
    return
  }
  const result = new URL(location.href).searchParams.get('auth')
  if (!navigator.onLine) return isAccount(cached) ? cached : undefined
  try {
    const res = await fetch('/api/auth/me', { cache: 'no-store', signal: AbortSignal.timeout(5000) })
    if (res.status === 401) {
      localStorage.removeItem(activeKey)
      return
    }
    if (!res.ok) throw Error('server unavailable')
    const { user } = await res.json()
    if (!isAccount(user)) throw Error('invalid user')
    localStorage.setItem(activeKey, JSON.stringify(user))
    localStorage.removeItem(switchKey)
    return user
  } catch {
    if (!result && isAccount(cached)) return cached
  }
}

// The old account's local database is retained, but never selected after logout.
export async function leaveAccount(owner: string) {
  localStorage.setItem(logoutKey, owner)
  localStorage.removeItem(activeKey)
  localStorage.setItem(switchKey, '1')
  try {
    await revokePending()
  } catch {
    /* next online session finishes revocation before login */
  }
}

export async function signIn() {
  await revokePending()
  location.assign('/api/auth/oidc/start' + (localStorage.getItem(switchKey) ? '?switch=1' : ''))
}
export async function oidcEnabled() {
  const status = await fetch('/api/auth/oidc/status', {
    cache: 'no-store',
    signal: AbortSignal.timeout(6000),
  })
  if (!status.ok) throw Error('unavailable')
  return (await status.json()).enabled === true
}
