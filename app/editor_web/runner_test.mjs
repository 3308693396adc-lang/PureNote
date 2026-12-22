import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { copyFileSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'

const dir = mkdtempSync(join(tmpdir(), 'editor suite '))
const runner = join(dir, 'run_tests.mjs')
const run = () => spawnSync(process.execPath, [runner], { encoding: 'utf8' })
try {
  copyFileSync(new URL('./run_tests.mjs', import.meta.url), runner)
  assert.equal(run().status, 1, 'empty suite must fail')

  const names = ['a_test.mjs', 'b.test.mjs', 'test_c.mjs', 'test_d_test.mjs']
  const record = name => writeFileSync(join(dir, name),
    `import {appendFileSync} from 'node:fs'; appendFileSync('ran', ${JSON.stringify(name + '\n')})`)
  for (const name of names) record(name)
  assert.equal(run().status, 1, 'missing roundtrip must fail before running tests')
  record('roundtrip.mjs')
  writeFileSync(join(dir, 'helper.mjs'), 'process.exit(9)')
  const result = run()
  assert.equal(result.status, 0, result.stderr)
  assert.deepEqual(readFileSync(join(dir, 'ran'), 'utf8').trim().split('\n'),
    [...names, 'roundtrip.mjs'].sort())
  writeFileSync(join(dir, 'a_test.mjs'), 'process.exit(7)')
  assert.equal(run().status, 7, 'propagate the failing script exit code')
} finally {
  rmSync(dir, { recursive: true, force: true })
}
