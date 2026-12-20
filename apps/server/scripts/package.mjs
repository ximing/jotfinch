import { execFileSync } from 'node:child_process'
import { mkdirSync, readdirSync } from 'node:fs'
import { fileURLToPath } from 'node:url'

const root = fileURLToPath(new URL('../../../', import.meta.url))
execFileSync('pnpm', ['run', 'build'], { stdio: 'inherit' })
mkdirSync(root + 'artifacts', { recursive: true })
const files = [
  'package.json',
  'pnpm-workspace.yaml',
  'pnpm-lock.yaml',
  'apps/server/package.json',
  'apps/server/README.md',
  'apps/server/.env.example',
  'apps/server/migrations/meta/_journal.json',
  ...readdirSync('migrations')
    .filter((f) => f.endsWith('.sql'))
    .map((f) => 'apps/server/migrations/' + f),
  ...readdirSync('src')
    .filter((f) => f.endsWith('.ts'))
    .map((f) => 'apps/server/dist/' + f.slice(0, -3) + '.js'),
]
const out = 'artifacts/jotfinch-server.tar.gz'
execFileSync('tar', ['-czf', out, ...files], { cwd: root, env: { ...process.env, COPYFILE_DISABLE: '1' } })
console.log(out)
