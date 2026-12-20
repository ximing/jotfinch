export type S3 = {
  endpoint: string
  bucket: string
  region: string
  accessKeyId: string
  secretAccessKey: string
}
export type OidcConfig = {
  issuer: string
  clientId: string
  clientSecret: string
  audience: string
  redirectUri: string
  sessionSecret: string
}
export type Config = {
  key?: string
  oidc?: OidcConfig
  origin?: string
  sqlite: string
  databaseUrl?: string
  webRoot?: string
  s3?: S3
}

function serverUrl(s: string, production: boolean) {
  const u = new URL(s)
  const loopback = !production && ['localhost', '127.0.0.1', '[::1]'].includes(u.hostname)
  if (
    u.username ||
    u.password ||
    u.search ||
    u.hash ||
    !(u.protocol === 'https:' || (loopback && u.protocol === 'http:'))
  )
    throw Error('Invalid secure endpoint')
  return u
}

export function configuration(env: NodeJS.ProcessEnv): Config {
  const production = env.NODE_ENV === 'production'
  const origin = env.PUBLIC_ORIGIN ? serverUrl(env.PUBLIC_ORIGIN, production) : undefined
  if (origin && origin.origin !== env.PUBLIC_ORIGIN) throw Error('Expected PUBLIC_ORIGIN without path')
  const result: Config = {
    origin: origin?.origin,
    sqlite: env.SQLITE_PATH || '.data/jotfinch.sqlite',
    databaseUrl: env.DATABASE_URL || undefined,
    webRoot: env.WEB_ROOT || undefined,
  }
  const {
    OIDC_ISSUER,
    OIDC_CLIENT_ID: clientId,
    OIDC_CLIENT_SECRET: clientSecret,
    OIDC_AUDIENCE: audience,
    OIDC_REDIRECT_URI: redirectUri,
    SESSION_SECRET: sessionSecret,
  } = env
  if (
    production ||
    [OIDC_ISSUER, clientId, clientSecret, audience, redirectUri, sessionSecret].some(Boolean)
  ) {
    if (
      !origin ||
      !OIDC_ISSUER ||
      !clientId ||
      !clientSecret ||
      !audience ||
      !sessionSecret ||
      sessionSecret.length < 32 ||
      redirectUri !== origin.origin + '/api/auth/oidc/callback' ||
      env.JOTFINCH_SYNC_KEY
    )
      throw Error('Incomplete or conflicting OIDC settings')
    const issuer = serverUrl(OIDC_ISSUER, production).href.replace(/\/$/, '')
    result.oidc = { issuer, clientId, clientSecret, audience, redirectUri, sessionSecret }
  } else {
    const key = env.JOTFINCH_SYNC_KEY
    if (!key || key.length < 16 || key.length > 512 || !/^[!-~]+$/.test(key))
      throw Error('Set OIDC configuration or a local development key')
    result.key = key
  }
  if (env.S3_BUCKET) {
    const {
      S3_ENDPOINT: endpoint,
      S3_BUCKET: bucket,
      S3_ACCESS_KEY_ID: accessKeyId,
      S3_SECRET_ACCESS_KEY: secretAccessKey,
    } = env
    if (!endpoint || !accessKeyId || !secretAccessKey) throw Error('Missing S3 configuration')
    serverUrl(endpoint, production)
    result.s3 = { endpoint, bucket, accessKeyId, secretAccessKey, region: env.S3_REGION || 'us-east-1' }
  }
  return result
}
