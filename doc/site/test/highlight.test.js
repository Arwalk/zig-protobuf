'use strict'

const { test, before } = require('node:test')
const assert = require('node:assert/strict')
const highlight = require('../extensions/highlight.js')

let highlighter

before(async () => {
  highlighter = await highlight.createHighlighter()
})

/** A converted source block, as Asciidoctor writes it. */
const block = (lang, code) =>
  `<div class="listingblock">\n<div class="content">\n<pre class="highlightjs highlight">` +
  `<code class="language-${lang} hljs" data-lang="${lang}">${code}</code></pre>\n</div>\n</div>`

/** The text of highlighted HTML, without its tags. */
const text = (html) =>
  html
    .replace(/<[^>]+>/g, '')
    .replace(/&#x([0-9a-f]+);/gi, (_, hex) => String.fromCodePoint(parseInt(hex, 16)))
    .replace(/&#(\d+);/g, (_, dec) => String.fromCodePoint(Number(dec)))
    .replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&quot;/g, '"').replace(/&amp;/g, '&')

test('the languages of the documentation', () => {
  assert.equal(highlight.languageOf('zig'), 'zig')
  assert.equal(highlight.languageOf('protobuf'), 'proto')
  assert.equal(highlight.languageOf('proto'), 'proto')
  assert.equal(highlight.languageOf('sh'), 'shellscript')
  assert.equal(highlight.languageOf('shell'), 'shellscript')
  assert.equal(highlight.languageOf('console'), 'shellsession')
  assert.equal(highlight.languageOf('text'), null)
})

test('a Zig block is highlighted at build time', () => {
  const code = 'pub fn main() !void {\n    const x: u32 = 1; // one\n    _ = x;\n}'
  const html = highlight.highlightHtml(block('zig', code), highlighter)
  // Each token has its colour in the light theme, and in the dark theme.
  assert.match(html, /<span style="color:#[0-9A-Fa-f]{6};--shiki-dark:#[0-9A-Fa-f]{6}">/)
  // The class that the theme highlights in the browser is gone.
  assert.doesNotMatch(html, /\bhljs\b/)
  assert.match(html, /data-lang="zig"/)
  assert.equal(text(html.match(/<code[^>]*>([\s\S]*)<\/code>/)[1]), code)
})

test('the comments have a readable grey in the dark theme', () => {
  const html = highlight.highlightHtml(block('zig', '// a comment\nconst x = 1;'), highlighter)
  // github-dark has #6A737D, 3.3:1 on the dark code background: GitHub's own dark mode has #8B949E.
  assert.match(html, /--shiki-dark:#8B949E">\/\/ a comment/i)
  assert.doesNotMatch(html, /--shiki-dark:#6A737D/i)
})

test('the escaped text of a block keeps its characters', () => {
  const html = highlight.highlightHtml(block('protobuf', 'message A {\n  map&lt;string, string&gt; m = 1; // &amp; "x"\n}'), highlighter)
  assert.equal(text(html.match(/<code[^>]*>([\s\S]*)<\/code>/)[1]), 'message A {\n  map<string, string> m = 1; // & "x"\n}')
})

test('blocks that are not highlighted', () => {
  const plain = block('text', 'project_name: zig-protobuf')
  assert.equal(highlight.highlightHtml(plain, highlighter), plain)
  // A block with callouts holds markup: it is left as it is.
  const callouts = block('zig', 'const x = 1; <b class="conum">(1)</b>')
  assert.equal(highlight.highlightHtml(callouts, highlighter), callouts)
})

test('the pages of the site are highlighted', async () => {
  const listeners = {}
  const context = { on: (event, listener) => (listeners[event] = listener), once: (event, listener) => (listeners[event] = listener) }
  highlight.register.call(context)
  const pages = [{ src: { family: 'page' }, contents: Buffer.from(block('zig', 'const x = 1;')) }]
  const contentCatalog = { findBy: ({ family }) => pages.filter((page) => page.src.family === family) }
  await listeners.documentsConverted({ contentCatalog })
  assert.match(pages[0].contents.toString(), /<span style="color:/)
})

/** A UI catalog with the given asset paths. */
function catalog (paths) {
  const files = paths.map((path) => ({ type: 'asset', path, contents: Buffer.from('old') }))
  return { files, findByType: (type) => files.filter((file) => file.type === type) }
}

/** Calls the uiLoaded listener of the extension with the catalog. */
function uiLoaded (uiCatalog) {
  const listeners = {}
  const context = { on: (event, listener) => (listeners[event] = listener), once: (event, listener) => (listeners[event] = listener) }
  highlight.register.call(context)
  listeners.uiLoaded({ uiCatalog })
}

test('the highlighter of the UI no longer runs in the browser', () => {
  const uiCatalog = catalog(['js/site.js', 'js/vendor/highlight.js'])
  uiLoaded(uiCatalog)
  assert.equal(uiCatalog.files[0].contents.toString(), 'old')
  assert.doesNotMatch(uiCatalog.files[1].contents.toString(), /hljs/)
})

test('a UI without a highlighter is an error', () => {
  assert.throws(() => uiLoaded(catalog(['js/site.js'])), /js\/vendor\/highlight\.js/)
})
