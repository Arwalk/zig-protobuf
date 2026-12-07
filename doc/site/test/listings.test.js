'use strict'

const { test } = require('node:test')
const assert = require('node:assert/strict')
const listings = require('../extensions/listings.js')
const { checkPage } = listings

const lines = (findings) => findings.map((finding) => finding.line)

test('a block that only includes an example', () => {
  const page = '= Page\n\n[source,zig]\n----\n\ninclude::example$example/src/main.zig[]\n\n----\n'
  assert.deepEqual(checkPage(page), [])
})

test('several includes and attributes', () => {
  const page = '[source,zig]\n----\ninclude::example$a.zig[tag=x,indent=0]\ninclude::example$b.zig[lines=1..2]\n----\n'
  assert.deepEqual(checkPage(page), [])
})

test('shell commands are typed by hand', () => {
  assert.deepEqual(checkPage('[source,sh]\n----\nzig build\n----\n'), [])
  assert.deepEqual(checkPage('[source,console,subs=attributes+]\n----\n$ zig fetch {x}\n----\n'), [])
  assert.deepEqual(checkPage('[,shell]\n----\nls\n----\n'), [])
})

test('code typed in a listing block', () => {
  assert.deepEqual(lines(checkPage('text\n\n[source,zig]\n----\nconst x = 1;\n----\n')), [4])
  assert.deepEqual(lines(checkPage('----\nconst x = 1;\n----\n')), [1])
  assert.deepEqual(lines(checkPage('[source,zig]\n------\ninclude::example$a.zig[]\nx\n------\n')), [2])
})

test('a literal block', () => {
  assert.deepEqual(lines(checkPage('....\nsome text\n....\n')), [1])
})

test('an include of something other than an example', () => {
  assert.deepEqual(lines(checkPage('[source,zig]\n----\ninclude::partial$x.adoc[]\n----\n')), [2])
})

test('a source paragraph without delimiters', () => {
  assert.deepEqual(lines(checkPage('a\n\n[source,zig]\nconst x = 1;\n')), [3])
  assert.deepEqual(checkPage('[source,sh]\nzig build\n'), [])
})

test('an indented paragraph is a literal block', () => {
  assert.deepEqual(lines(checkPage('a\n\n  const x = 1;\n')), [3])
  assert.deepEqual(lines(checkPage('\tconst x = 1;\n')), [1])
  // A list item that goes on, on an indented line, is text.
  assert.deepEqual(checkPage('* an item\n  that goes on\n'), [])
})

test('code in a comment block', () => {
  assert.deepEqual(checkPage('////\n----\nconst x = 1;\n----\n////\n'), [])
})

test('a block that is not closed', () => {
  assert.deepEqual(lines(checkPage('a\n\n[source,zig]\n----\ninclude::example$a.zig[]\n')), [4])
})

test('line numbers with CRLF', () => {
  assert.deepEqual(lines(checkPage('a\r\n\r\n[source,zig]\r\n----\r\nx\r\n----\r\n')), [4])
  assert.deepEqual(checkPage('[source,zig]\r\n----\r\ninclude::example$a.zig[]\r\n----\r\n'), [])
})

test('each finding says what is wrong', () => {
  const [finding] = checkPage('[source,zig]\n----\nconst x = 1;\n----\n')
  assert.match(finding.message, /include::example\$/)
})

test('a Markdown fence', () => {
  assert.deepEqual(lines(checkPage('a\n\n```zig\nconst x = 1;\n```\n')), [3])
  assert.deepEqual(lines(checkPage('```\ntext\n```\n')), [1])
})

test('listing and literal paragraphs', () => {
  assert.deepEqual(lines(checkPage('[listing]\nconst x = 1;\n')), [1])
  assert.deepEqual(lines(checkPage('[literal]\nconst x = 1;\n')), [1])
  assert.deepEqual(lines(checkPage('[listing]\n----\nconst x = 1;\n----\n')), [2])
})

test('a style with an id, a role or an option', () => {
  assert.deepEqual(lines(checkPage('[source#main.big%linenums,zig]\nconst x = 1;\n')), [1])
  assert.deepEqual(lines(checkPage('[,zig]\nconst x = 1;\n')), [1])
})

test('a title, an anchor or a comment above a block', () => {
  const include = '----\ninclude::example$a.zig[]\n----\n'
  assert.deepEqual(checkPage('[source,zig]\n.Main\n' + include), [])
  assert.deepEqual(checkPage('.Main\n[source,zig]\n' + include), [])
  assert.deepEqual(checkPage('[[main]]\n[source,zig]\n' + include), [])
  assert.deepEqual(checkPage('[source,zig]\n// a comment\n' + include), [])
  assert.deepEqual(checkPage('[source,sh]\n.Build\n----\nzig build\n----\n'), [])
  assert.deepEqual(lines(checkPage('[source,zig]\n.Main\n----\nconst x = 1;\n----\n')), [3])
})

/** Calls the contentClassified listener with a catalog of `files`, and returns the errors. */
function classified (files) {
  const errors = []
  const listeners = {}
  const context = {
    on: (event, listener) => (listeners[event] = listener),
    getLogger: () => ({ error: (data, message) => errors.push({ path: data.file.path, line: data.line, message }) }),
  }
  listings.register.call(context)
  const contentCatalog = { findBy: ({ family }) => files.filter((file) => file.src.family === family) }
  listeners.contentClassified({ contentCatalog })
  return errors.map(({ path, line }) => `${path}:${line}`)
}

test('pages and partials are checked', () => {
  const file = (family, path, text) => ({ src: { family, path }, contents: Buffer.from(text) })
  const code = '----\nconst x = 1;\n----\n'
  assert.deepEqual(
    classified([file('page', 'a.adoc', code), file('partial', 'b.adoc', code), file('example', 'c.zig', code)]),
    ['a.adoc:1', 'b.adoc:1'],
  )
})
