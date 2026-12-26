'use strict'

// Builds the API reference of the library into zig-out/docs, for the documentation site: the
// collector of doc/antora.yml runs it at the root of each version that it builds.
//
// The site is built with one version of Zig, and the code of an older tag, or of zig-master, may
// not compile with it. Then this writes a page that says so instead, so that the documentation of
// that version is still published, without its API reference.

const { spawnSync } = require('node:child_process')
const fs = require('node:fs')
const path = require('node:path')

const result = spawnSync('zig', ['build', 'docs'], { encoding: 'utf8' })
if (result.status === 0) process.exit(0)

const reason = result.error ? `zig could not run: ${result.error.message}` : result.stderr
const version = spawnSync('zig', ['version'], { encoding: 'utf8' })
const zig = version.status === 0 ? `Zig ${version.stdout.trim()}` : 'the Zig of the documentation build'
process.stderr.write(`The API reference could not be built with ${zig}:\n${reason}\n`)

const dir = path.join('zig-out', 'docs')
fs.mkdirSync(dir, { recursive: true })
fs.writeFileSync(
  path.join(dir, 'index.html'),
  `<!DOCTYPE html>
<html lang="en">
<head><meta charset="utf-8"><title>API reference</title></head>
<body>
<p>The API reference of this version could not be built with ${zig}, which builds this site.</p>
<p>To read it, run <code>zig build docs</code> in the sources of this version, with the version of Zig
that they need, then serve <code>zig-out/docs</code> with a web server.</p>
</body>
</html>
`,
)
