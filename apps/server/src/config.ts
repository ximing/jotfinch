export type S3 = {
  endpoint: string
  bucket: string
  region: string
  accessKeyId: string
  secretAccessKey: string
}
export type Config = {
  key: string
  origin?: string
  sqlite: string
  databaseUrl?: string
  webRoot?: string
  s3?: S3
}

export function configuration(env: NodeJS.ProcessEnv): Config {
  const key = env.JOTFINCH_SYNC_KEY
  if (!key || key.length < 16 || key.length > 512 || !/^[!-~]+$/.test(key)) {
    throw new Error('Set JOTFINCH_SYNC_KEY to a long random secret')
  }
  const origin = env.PUBLIC_ORIGIN ? new URL(env.PUBLIC_ORIGIN) : undefined
  if (env.NODE_ENV === 'production' && origin?.protocol !== 'https:') {
    throw new Error('Production requires PUBLIC_ORIGIN with HTTPS')
  }
  if (origin && (origin.origin !== env.PUBLIC_ORIGIN || !/^https?:$/.test(origin.protocol))) {
    throw new Error('Expected PUBLIC_ORIGIN without path or trailing slash')
  }
  const result: Config = {
    key,
    origin: origin?.origin,
    sqlite: env.SQLITE_PATH || '.data/jotfinch.sqlite',
    databaseUrl: env.DATABASE_URL || undefined,
    webRoot: env.WEB_ROOT || undefined,
  }
  if (env.S3_BUCKET) {
    const {
      S3_ENDPOINT: endpoint,
      S3_BUCKET: bucket,
      S3_ACCESS_KEY_ID: accessKeyId,
      S3_SECRET_ACCESS_KEY: secretAccessKey,
    } = env
    if (!endpoint || !accessKeyId || !secretAccessKey || !/^https?:$/.test(new URL(endpoint).protocol)) {
      throw new Error('Missing S3 configuration')
    }
    result.s3 = { endpoint, bucket, accessKeyId, secretAccessKey, region: env.S3_REGION || 'us-east-1' }
  }
  return result
}
