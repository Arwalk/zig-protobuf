'use strict'

const { test, before, after } = require('node:test')
const assert = require('node:assert/strict')
const { execFileSync } = require('node:child_process')
const fs = require('node:fs')
const os = require('node:os')
const path = require('node:path')
const refs = require('../extensions/refs.js')

let repo

/** A repository with docs on master, v8.0.0 and v8.0.1, and none on zig-master and v7.0.0. */
before(() => {
  repo = fs.mkdtempSync(path.join(os.tmpdir(), 'refs-test-'))
  const git = (...args) => execFileSync('git', ['-C', repo, '-c', 'user.name=t', '-c', 'user.email=t@t', ...args])
  git('init', '-q', '-b', 'master')
  fs.writeFileSync(path.join(repo, 'a.txt'), 'a')
  git('add', '-A')
  git('commit', '-qm', 'first')
  git('tag', 'v7.0.0')
  git('branch', 'zig-master')
  fs.mkdirSync(path.join(repo, 'doc'))
  fs.writeFileSync(path.join(repo, 'doc', 'antora.yml'), 'name: ROOT\n')
  git('add', '-A')
  git('commit', '-qm', 'docs')
  git('tag', 'v8.0.0')
  git('tag', 'v8.0.1')
  git('tag', 'other')
})

after(() => fs.rmSync(repo, { recursive: true, force: true }))

const options = { branches: ['master', 'zig-master'], tagPatterns: ['v*'], startPath: 'doc', exclude: [] }

test('only the refs that have docs', () => {
  assert.deepEqual(refs.selectRefs(repo, options), { branches: ['master'], tags: ['v8.0.0', 'v8.0.1'] })
})

test('a branch that does not exist', () => {
  assert.deepEqual(refs.selectRefs(repo, { ...options, branches: ['master', 'nope'] }).branches, ['master'])
})

test('an excluded ref', () => {
  const selected = refs.selectRefs(repo, { ...options, exclude: ['v8.0.0', 'master'] })
  assert.deepEqual(selected, { branches: [], tags: ['v8.0.1'] })
})

/** A component version as Antora aggregates it. */
const version = (reftype, refname, fields = {}) => ({ name: 'ROOT', version: refname, origins: [{ reftype, refname }], ...fields })

test('without a release, master is the default', () => {
  const versions = [version('branch', 'master', { version: 'dev' }), version('branch', 'zig-master')]
  refs.annotate(versions)
  assert.equal(!!versions[0].prerelease, false)
  assert.equal(versions[1].prerelease, true)
  assert.equal(versions[0].displayVersion, 'master')
  assert.equal(versions[1].displayVersion, 'zig-master')
})

test('with a release, the branches are prereleases', () => {
  const versions = [
    version('branch', 'master', { version: 'dev', asciidoc: { attributes: { other: 'x' } } }),
    version('tag', 'v8.0.1', { version: '8.0.1' }),
  ]
  refs.annotate(versions)
  assert.equal(versions[0].prerelease, true)
  assert.equal(!!versions[1].prerelease, false)
  assert.equal(versions[0].displayVersion, 'master')
  assert.equal(versions[1].displayVersion, undefined)
  assert.deepEqual(versions[0].asciidoc.attributes, { other: 'x', 'git-ref': 'master' })
  assert.deepEqual(versions[1].asciidoc.attributes, { 'git-ref': 'v8.0.1' })
})

/** Registers the extension, and returns its listeners and the variables it updated. */
function registered (config = {}) {
  const listeners = {}
  const updates = []
  const logger = { info: () => {}, warn: () => {} }
  const context = {
    on: (event, listener) => (listeners[event] = listener),
    once: (event, listener) => (listeners[event] = listener),
    getLogger: () => logger,
    updateVariables: (variables) => updates.push(variables),
  }
  // As Antora does: it only passes the config to a function that declares a parameter.
  if (refs.register.length) refs.register.call(context, { config })
  else refs.register.call(context)
  return { listeners, updates }
}

test('the playbook gets the selected refs', () => {
  const { listeners, updates } = registered({ exclude: ['v8.0.0'] })
  const source = { url: path.basename(repo), branches: ['master', 'zig-master'], tags: 'v*', startPath: 'doc' }
  const playbook = Object.freeze({ dir: path.dirname(repo), site: { title: 't' }, content: Object.freeze({ sources: [source] }) })
  listeners.playbookBuilt({ playbook })
  assert.equal(updates.length, 1)
  const updated = updates[0].playbook
  assert.equal(updated.site, playbook.site)
  assert.deepEqual(updated.content.sources[0], { ...source, branches: ['master'], tags: ['v8.0.1'] })
})

test('the component versions are annotated', () => {
  const { listeners } = registered()
  const contentAggregate = [version('branch', 'master', { version: 'dev' })]
  listeners.contentAggregated({ contentAggregate })
  assert.equal(contentAggregate[0].displayVersion, 'master')
})
