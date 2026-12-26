'use strict'

// Some includes take lines by number from a generated file, which cannot hold tags. The README
// shows the same lines, and `zig build check-readme` checks them against the file: these tests
// check that the numbers still point at them.

const { test } = require('node:test')
const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')

const repo = path.join(__dirname, '..', '..', '..')
const read = (file) => fs.readFileSync(path.join(repo, file), 'utf8').replace(/\r\n/g, '\n')

/** The lines `from..to` of the example file that the page includes, and the README block. */
function excerpts (page, example) {
  const include = new RegExp(`^include::example\\$example/${example.replace(/[.]/g, '\\.')}\\[lines=(\\d+)\\.\\.(\\d+)\\]$`, 'm')
  const match = include.exec(read(`doc/modules/ROOT/pages/${page}`))
  assert.ok(match, `${page} includes ${example} by line numbers`)
  const [from, to] = [Number(match[1]), Number(match[2])]
  const lines = read(`doc/example/${example}`).split('\n').slice(from - 1, to).join('\n')

  const marker = `<!-- excerpt: doc/example/${example} -->\n\`\`\`zig\n`
  const readme = read('README.md')
  const start = readme.indexOf(marker)
  assert.ok(start !== -1, `the README has an excerpt of ${example}`)
  const block = readme.slice(start + marker.length, readme.indexOf('\n```', start + marker.length))
  return { lines, block }
}

test('the generated code of generating-code.adoc is the excerpt of the README', () => {
  const { lines, block } = excerpts('generating-code.adoc', 'src/proto/example.pb.zig')
  assert.equal(lines, block)
})
