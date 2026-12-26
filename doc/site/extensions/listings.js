'use strict'

// The code of a page must come from a source that CI builds and runs, so that it cannot drift
// from the code. Thus a listing or literal block only holds `include::example$…[]` lines, except
// the shell commands. Any other code in a page or a partial is an error.

const SHELL = new Set(['sh', 'shell', 'console'])
const CODE_STYLES = new Set(['source', 'listing', 'literal'])
const MESSAGE =
  'a code block must only hold include::example$…[] lines, which take code that CI builds and ' +
  'runs, or be a sh, shell or console block'
const FENCE_MESSAGE = 'use a [source] block with ---- delimiters, not a ``` fence: ' + MESSAGE
const INCLUDE = /^include::example\$[^[\]]+\[[^\]]*\]$/

/**
 * The style and the language of a block attribute line such as `[source#id,zig]`, or `null`.
 * The id, roles and options of the style are dropped.
 */
function blockAttributes (line) {
  const match = /^\[([^[\]]*)\]$/.exec(line)
  if (!match) return null
  const positional = match[1].split(',').filter((entry) => !entry.includes('='))
  const style = (positional[0] || '').trim().replace(/[#.%].*$/, '')
  return { style, language: (positional[1] || '').trim() }
}

/** If the attributes make a block or a paragraph code. */
const isCode = (attributes) =>
  attributes !== null && (CODE_STYLES.has(attributes.style) || (attributes.style === '' && attributes.language !== ''))

const isShell = (attributes) => attributes !== null && SHELL.has(attributes.language)

/** The code of a page that is typed by hand, as `{ line, message }` with 1-based line numbers. */
function checkPage (text) {
  const lines = text.split(/\r?\n/)
  const findings = []
  const report = (index, message = MESSAGE) => findings.push({ line: index + 1, message })

  // The attributes of the next block, and the line that set them.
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

    if (/^```/.test(line)) {
      report(i, FENCE_MESSAGE)
      const close = lines.findIndex((entry, n) => n > i && /^```\s*$/.test(entry))
      i = close === -1 ? lines.length : close
      attributes = null
      continue
    }

    if (/^(-{4,}|\.{4,})$/.test(line)) {
      const close = lines.indexOf(line, i + 1)
      if (close === -1) {
        report(i, 'the block is not closed')
        break
      }
      const shell = line[0] === '-' && isShell(attributes)
      const body = lines.slice(i + 1, close)
      if (!shell && body.some((entry) => entry.trim() !== '' && !INCLUDE.test(entry))) report(i)
      attributes = null
      i = close
      continue
    }

    const parsed = blockAttributes(line)
    if (parsed) {
      // A line such as `[#id]` adds to the attributes of the block, without a style.
      if (parsed.style !== '' || parsed.language !== '' || attributes === null) {
        attributes = parsed
        attributesIndex = i
      }
      continue
    }

    // A comment, an anchor or a title between the attributes and the block.
    if (/^\/\/(?!\/)/.test(line) || /^\[\[.*\]\]$/.test(line) || /^\.[^.\s]/.test(line)) continue

    if (line.trim() === '') {
      attributes = null
      continue
    }

    if (isCode(attributes) && !isShell(attributes)) {
      // A code paragraph, without delimiters.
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
    for (const family of ['page', 'partial']) {
      for (const file of contentCatalog.findBy({ family })) {
        for (const { line, message } of checkPage(file.contents.toString())) {
          logger.error({ file: file.src, line }, message)
        }
      }
    }
  })
}
