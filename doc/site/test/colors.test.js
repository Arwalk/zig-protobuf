'use strict'

// The colours of the site, in supplemental-ui/css/zig-protobuf.css: the dark values are written
// twice (for the system theme and for the choice of the reader), and every pair of the dark theme
// must be readable.

const { test } = require('node:test')
const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')

const css = fs.readFileSync(path.join(__dirname, '..', 'supplemental-ui', 'css', 'zig-protobuf.css'), 'utf8')

/** The custom properties of the block that starts with `start`, as an object. */
function variables (start) {
  const at = css.indexOf(start)
  assert.notEqual(at, -1, start)
  const body = css.slice(at + start.length, css.indexOf('}', at))
  return Object.fromEntries([...body.matchAll(/--zp-([a-z0-9-]+):\s*([^;]+);/g)].map(([, name, value]) => [name, value.trim()]))
}

const light = variables(':root {')
const system = variables('@media screen and (prefers-color-scheme: dark) {\n  :root:not([data-theme="light"]) {')
const chosen = variables('@media screen {\n  :root[data-theme="dark"] {')

/** The contrast of two colours, as WCAG defines it. */
function contrast (a, b) {
  const luminance = (hex) => {
    const [r, g, b] = [1, 3, 5].map((i) => parseInt(hex.slice(i, i + 2), 16) / 255)
      .map((c) => (c <= 0.03928 ? c / 12.92 : ((c + 0.055) / 1.055) ** 2.4))
    return 0.2126 * r + 0.7152 * g + 0.0722 * b
  }
  const [high, low] = [luminance(a), luminance(b)].sort((x, y) => y - x)
  return (high + 0.05) / (low + 0.05)
}

test('the dark values are the same for the system theme and for the choice of the reader', () => {
  assert.deepEqual(chosen, system)
})

test('each colour has a light and a dark value', () => {
  assert.deepEqual(Object.keys(system).sort(), Object.keys(light).sort())
})

test('the text of the dark theme is readable', () => {
  const pairs = [
    ['text', 'page'], ['doc-text', 'page'], ['heading', 'page'], ['muted', 'page'], ['muted', 'panel'], ['faint', 'page'],
    ['faint', 'panel'], ['link', 'page'], ['link', 'panel'], ['link', 'code-bg'], ['link', 'start-bg'], ['link', 'footer-bg'],
    ['link', 'menu-bg'], ['caption', 'panel'], ['component-title', 'panel'], ['lead', 'page'], ['doc-text', 'start-bg'],
    ['doc-text', 'sidebar'], ['footer-text', 'footer-bg'], ['inline-code', 'code-bg'], ['code-text', 'code-bg'],
    ['toolbox', 'code-bg'], ['input-text', 'input-bg'], ['input-disabled-text', 'input-disabled'], ['toc-accent', 'page'],
    ['toc-active', 'page'], ['chip-text', 'chip'], ['text', 'menu-bg'], ['text', 'menu-hover'], ['result-title', 'menu-bg'],
    ['result-text', 'menu-bg'], ['result-component', 'menu-bg'], ['result-section', 'menu-bg'], ['result-highlight', 'menu-bg'],
  ]
  for (const [text, background] of pairs) {
    const ratio = contrast(system[text], system[background])
    assert.ok(ratio >= 4.5, `${text} ${system[text]} on ${background} ${system[background]}: ${ratio.toFixed(2)}`)
  }
  for (const header of ['header', 'header-hover']) assert.ok(contrast('#ffffff', system[header]) >= 4.5, header)
})
