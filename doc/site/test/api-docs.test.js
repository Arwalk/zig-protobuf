'use strict'

const { test } = require('node:test')
const assert = require('node:assert/strict')
const { spawnSync } = require('node:child_process')
const fs = require('node:fs')
const os = require('node:os')
const path = require('node:path')

const script = path.join(__dirname, '..', 'api-docs.js')

/**
 * Runs the script in a new directory, with a `zig` on the PATH that runs `zigScript` (a shell
 * script). Returns the result and the directory.
 */
function run (zigScript) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'api-docs-test-'))
  const bin = path.join(dir, 'bin')
  fs.mkdirSync(bin)
  fs.writeFileSync(path.join(bin, 'zig'), `#!/bin/sh\n${zigScript}\n`, { mode: 0o755 })
  const result = spawnSync(process.execPath, [script], {
    cwd: dir,
    encoding: 'utf8',
    env: { ...process.env, PATH: `${bin}${path.delimiter}${process.env.PATH}` },
  })
  return { result, dir }
}

const index = (dir) => fs.readFileSync(path.join(dir, 'zig-out', 'docs', 'index.html'), 'utf8')

test('the API reference that zig builds is kept', () => {
  const { result, dir } = run('mkdir -p zig-out/docs && echo autodoc > zig-out/docs/index.html')
  try {
    assert.equal(result.status, 0, result.stderr)
    assert.equal(index(dir).trim(), 'autodoc')
  } finally {
    fs.rmSync(dir, { recursive: true, force: true })
  }
})

test('a failed build gives a page that says so, not a failed site', () => {
  const { result, dir } = run('echo "error: expected bitpack" >&2; exit 1')
  try {
    assert.equal(result.status, 0, result.stderr)
    assert.match(index(dir), /could not be built/)
    assert.match(index(dir), /zig build docs/)
    assert.match(result.stderr, /expected bitpack/)
  } finally {
    fs.rmSync(dir, { recursive: true, force: true })
  }
})

test('a missing zig gives the same page', () => {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'api-docs-test-'))
  try {
    const result = spawnSync(process.execPath, [script], { cwd: dir, encoding: 'utf8', env: { ...process.env, PATH: '' } })
    assert.equal(result.status, 0, result.stderr)
    assert.match(index(dir), /could not be built/)
  } finally {
    fs.rmSync(dir, { recursive: true, force: true })
  }
})
