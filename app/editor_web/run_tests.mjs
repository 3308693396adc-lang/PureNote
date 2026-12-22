import { spawnSync } from 'node:child_process'
import { readdirSync } from 'node:fs'
import { fileURLToPath } from 'node:url'

const cwd = fileURLToPath(new URL('.', import.meta.url))
const tests = readdirSync(cwd, { withFileTypes: true })
  .filter(entry => entry.isFile())
  .map(entry => entry.name)
  .filter(name => name === 'roundtrip.mjs' || /^(?:test_.*|.*[._]test)\.mjs$/.test(name))
  .sort()

if (!tests.includes('roundtrip.mjs') || tests.length < 2) {
  throw new Error('Expected roundtrip.mjs and at least one editor regression test')
}
for (const test of tests) {
  console.log(`[editor] ${test}`)
  const result = spawnSync(process.execPath, [test], { cwd, stdio: 'inherit' })
  if (result.error) throw result.error
  if (result.status !== 0) process.exit(result.status ?? 1)
}
console.log(`[editor] ${tests.length} scripts passed`)
