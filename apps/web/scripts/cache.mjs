import { readFileSync, writeFileSync, readdirSync } from 'node:fs'
import { createHash } from 'node:crypto'
import { gzipSync } from 'node:zlib'
const assets = readdirSync('dist/assets').map((name) => '/assets/' + name)
const manifest = JSON.parse(readFileSync('dist/site.webmanifest', 'utf8'))
const files = ['/index.html', '/favicon.ico', '/site.webmanifest', ...manifest.icons.map(({ src }) => src), ...assets]
const hash = createHash('sha256')
let size = 0
for (const file of files) {
  const bytes = readFileSync('dist' + file)
  hash.update(bytes)
  if (file.endsWith('.js')) size += gzipSync(bytes).length
}
const version = hash.digest('hex').slice(0, 16)
const worker = readFileSync('scripts/worker.js', 'utf8')
writeFileSync(
  'dist/sw.js',
  'const cacheKey="jotfinch-' + version + '"; const assets=' + JSON.stringify(files) + ';\n' + worker,
)
console.log('Compressed JS', (size / 1024).toFixed(1), 'KiB')
if (size > 200 * 1024) throw Error('JS budget exceeded')
