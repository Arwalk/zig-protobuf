'use strict'

const { test } = require('node:test')
const assert = require('node:assert/strict')
const fs = require('node:fs')
const path = require('node:path')
const vm = require('node:vm')

const source = fs.readFileSync(path.join(__dirname, '..', 'supplemental-ui', 'js', 'theme.js'), 'utf8')

/** Runs the script in a page with a toggle button, the given system theme and storage. */
function page ({ systemDark = false, stored = null, storage = true, oldSafari = false } = {}) {
  const attributes = {}
  const items = stored ? { 'zig-protobuf-theme': stored } : {}
  const listeners = {}
  const button = {
    hidden: true,
    attributes: {},
    setAttribute (name, value) { this.attributes[name] = String(value) },
    addEventListener: (event, listener) => (listeners[event] = listener),
  }
  const failing = () => { throw new Error('storage is disabled') }
  const localStorage = storage
    ? { getItem: (key) => items[key] ?? null, setItem: (key, value) => (items[key] = value), removeItem: (key) => delete items[key] }
    : { getItem: failing, setItem: failing, removeItem: failing }
  const document = {
    documentElement: {
      getAttribute: (name) => attributes[name] ?? null,
      setAttribute: (name, value) => (attributes[name] = value),
      removeAttribute: (name) => delete attributes[name],
    },
    getElementById: (id) => (id === 'theme-toggle' ? button : null),
  }
  const media = { matches: systemDark, listeners: [] }
  if (oldSafari) media.addListener = (listener) => media.listeners.push(listener)
  else media.addEventListener = (event, listener) => media.listeners.push(listener)
  const windowListeners = {}
  const window = {
    localStorage,
    matchMedia: () => media,
    addEventListener: (event, listener) => (windowListeners[event] = listener),
  }
  window.window = window
  vm.runInNewContext(source, { window, document, localStorage })
  return {
    window,
    attributes,
    items,
    button,
    click: () => listeners.click(),
    /** The system switches to the other theme. */
    systemChanges: () => { media.matches = !media.matches; media.listeners.forEach((listener) => listener()) },
    windowListeners,
  }
}

test('the theme of a page', () => {
  const { themeFor } = page().window.zigProtobufTheme
  assert.equal(themeFor(null, false), 'light')
  assert.equal(themeFor(null, true), 'dark')
  assert.equal(themeFor('dark', false), 'dark')
  assert.equal(themeFor('light', true), 'light')
  assert.equal(themeFor('something else', true), 'dark')
})

test('what a click stores', () => {
  // The objects come from the context of the page: copy them, to compare them with objects of the test.
  const nextChoice = (...args) => ({ ...page().window.zigProtobufTheme.nextChoice(...args) })
  assert.deepEqual(nextChoice('light', false), { theme: 'dark', stored: 'dark' })
  // Back to the theme of the system: the choice is forgotten, and the page follows the system again.
  assert.deepEqual(nextChoice('dark', false), { theme: 'light', stored: null })
  assert.deepEqual(nextChoice('light', true), { theme: 'dark', stored: null })
  assert.deepEqual(nextChoice('dark', true), { theme: 'light', stored: 'light' })
})

test('the button shows, and says what it does', () => {
  const { button } = page({ systemDark: false })
  assert.equal(button.hidden, false)
  assert.equal(button.attributes['aria-label'], 'Switch to dark theme')
  assert.equal(page({ systemDark: true }).button.attributes['aria-label'], 'Switch to light theme')
  assert.equal(page({ systemDark: false, stored: 'dark' }).button.attributes['aria-label'], 'Switch to light theme')
})

test('a click switches the theme and remembers it', () => {
  const p = page({ systemDark: false })
  p.click()
  assert.equal(p.attributes['data-theme'], 'dark')
  assert.equal(p.items['zig-protobuf-theme'], 'dark')
  assert.equal(p.button.attributes['aria-label'], 'Switch to light theme')

  p.click()
  // The theme of the system again: nothing is stored, and the page follows the system.
  assert.equal(p.attributes['data-theme'], undefined)
  assert.equal(p.items['zig-protobuf-theme'], undefined)
  assert.equal(p.button.attributes['aria-label'], 'Switch to dark theme')
})

test('without storage, a click still switches the theme of the page', () => {
  const p = page({ systemDark: false, storage: false })
  p.click()
  assert.equal(p.attributes['data-theme'], 'dark')
})

test('the label follows a change of the system theme', () => {
  const p = page({ systemDark: false })
  p.systemChanges()
  assert.equal(p.button.attributes['aria-label'], 'Switch to light theme')
  assert.equal(page({ oldSafari: true }).button.attributes['aria-label'], 'Switch to dark theme')
  const old = page({ systemDark: false, oldSafari: true })
  old.systemChanges()
  assert.equal(old.button.attributes['aria-label'], 'Switch to light theme')
})

test('a choice made in another tab applies', () => {
  const p = page({ systemDark: false })
  p.items['zig-protobuf-theme'] = 'dark'
  p.windowListeners.storage({ key: 'zig-protobuf-theme' })
  assert.equal(p.attributes['data-theme'], 'dark')
  assert.equal(p.button.attributes['aria-label'], 'Switch to light theme')

  delete p.items['zig-protobuf-theme']
  p.windowListeners.storage({ key: 'zig-protobuf-theme' })
  assert.equal(p.attributes['data-theme'], undefined)
})

test('a page that Back shows again takes the stored theme', () => {
  const p = page({ systemDark: false })
  p.items['zig-protobuf-theme'] = 'dark'
  p.windowListeners.pageshow({ persisted: true })
  assert.equal(p.attributes['data-theme'], 'dark')
})
