'use strict'

// The code of a page must come from a source that CI builds and runs, so that it cannot drift
// from the code. Thus a listing or literal block only holds `include::example$…[]` lines, except
// the shell commands. Any other code in a page is an error.

const SHELL = new Set(['sh', 'shell', 'console'])
const MESSAGE =
  'a code block must only hold include::example$…[] lines, which take code that CI builds and ' +
  'runs, or be a sh, shell or console block'
const INCLUDE = /^include::example\$[^[\]]+\[[^\]]*\]$/

/** The style and the language of a block attribute line such as `[source,zig]`, or `null`. */
function blockAttributes (line) {
  const match = /^\[([^[\]]*)\]$/.exec(line)
  if (!match) return null
  const positional = match[1].split(',').filter((entry) => !entry.includes('='))
  return { style: (positional[0] || '').trim(), language: (positional[1] || '').trim() }
}

/** The code of a page that is typed by hand, as `{ line, message }` with 1-based line numbers. */
function checkPage (text) {
  const lines = text.split(/\r?\n/)
  const findings = []
  const report = (index, message = MESSAGE) => findings.push({ line: index + 1, message })

  let attributes = null
  let attributesIndex = -1
  for (let i = 0; i < lines.length; i++) {
    const line = lines[i]

    if (/^\/{4,}$/.test(line)) {
      const close = lines.indexOf(line, i + 1)
      i = close === -1 ? lines.length : close
      attributes = null
      continue
    }

    const delimiter = /^(-{4,}|\.{4,})$/.test(line)
    if (delimiter) {
      const close = lines.indexOf(line, i + 1)
      if (close === -1) {
        report(i, 'the block is not closed')
        break
      }
      const shell = line[0] === '-' && attributes !== null && SHELL.has(attributes.language)
      const body = lines.slice(i + 1, close)
      if (!shell && body.some((entry) => entry.trim() !== '' && !INCLUDE.test(entry))) report(i)
      attributes = null
      i = close
      continue
    }

    const parsed = blockAttributes(line)
    if (parsed) {
      attributes = parsed
      attributesIndex = i
      continue
    }

    if (line.trim() === '') {
      attributes = null
      continue
    }

    if (attributes !== null && attributes.style === 'source' && !SHELL.has(attributes.language)) {
      // A source paragraph, without delimiters.
      report(attributesIndex)
    } else if (/^[ \t]/.test(line) && (i === 0 || lines[i - 1].trim() === '')) {
      // An indented paragraph is a literal block.
      report(i)
    }
    attributes = null
  }
  return findings
}

module.exports.checkPage = checkPage

module.exports.register = function () {
  const logger = this.getLogger('listings')
  this.on('contentClassified', ({ contentCatalog }) => {
    for (const page of contentCatalog.findBy({ family: 'page' })) {
      for (const { line, message } of checkPage(page.contents.toString())) {
        logger.error({ file: page.src, line }, message)
      }
    }
  })
}
