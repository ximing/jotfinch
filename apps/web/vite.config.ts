import { defineConfig } from 'vite'

const proxy = {
  '/api': { target: process.env.JOTFINCH_BACKEND || 'http://127.0.0.1:3031' },
  '/health': { target: process.env.JOTFINCH_BACKEND || 'http://127.0.0.1:3031' },
}
export default defineConfig({ server: { proxy }, preview: { proxy } })
