'use strict'

// Highlights the code blocks of the pages at build time, with Shiki and the grammars of VS Code,
// in the colours of its github-light theme, and of github-dark in the variable --shiki-dark, which
// the dark mode of the site uses. The default UI highlights them in the browser with a
// highlight.js that knows neither Zig nor protobuf: its script is replaced with an empty one.

const UI_PATH = 'js/vendor/highlight.js'
const THEMES = { light: 'github-light', dark: 'github-dark' }

/** The comments of github-dark are 3.3:1 on the dark code background: GitHub's own dark mode is greyer. */
const COLOR_REPLACEMENTS = { 'github-dark': { '#6a737d': '#8b949e' } }

/** The languages of the blocks, as Shiki names them. */
const LANGUAGES = {
  zig: 'zig',
  protobuf: 'proto',
  proto: 'proto',
  sh: 'shellscript',
  shell: 'shellscript',
  console: 'shellsession',
}

/** The Shiki language of a block of language `lang`, or `null` if it is not highlighted. */
function languageOf (lang) {
  return LANGUAGES[lang] ?? null
}

/** A Shiki highlighter for the languages of the documentation. */
async function createHighlighter () {
  const shiki = await import('shiki')
  return shiki.createHighlighter({ themes: Object.values(THEMES), langs: [...new Set(Object.values(LANGUAGES))] })
}

const unescape = (html) =>
  html.replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&quot;/g, '"').replace(/&#39;/g, "'").replace(/&amp;/g, '&')

/**
 * Highlights the source blocks of converted AsciiDoc. A block whose content holds markup, such as
 * callouts, is left as it is.
 */
function highlightHtml (html, highlighter) {
  return html.replace(/<code class="([^"]*)" data-lang="([^"]*)">([^<]*)<\/code>/g, (block, classes, lang, code) => {
    const language = languageOf(lang)
    if (!language) return block
    const highlighted = highlighter.codeToHtml(unescape(code), {
      lang: language,
      themes: THEMES,
      colorReplacements: COLOR_REPLACEMENTS,
    })
    const lines = highlighted.match(/<code>([\s\S]*)<\/code>/)[1]
    const kept = classes.split(' ').filter((name) => name !== 'hljs').join(' ')
    return `<code class="${kept}" data-lang="${lang}">${lines}</code>`
  })
}

module.exports.languageOf = languageOf
module.exports.createHighlighter = createHighlighter
module.exports.highlightHtml = highlightHtml

module.exports.register = function () {
  this.once('uiLoaded', ({ uiCatalog }) => {
    const file = uiCatalog.findByType('asset').find(({ path }) => path === UI_PATH)
    if (!file) throw new Error(`the UI has no ${UI_PATH} to replace`)
    file.contents = Buffer.from('// The code is highlighted at build time: see doc/site/extensions/highlight.js.\n')
  })

  this.on('documentsConverted', async ({ contentCatalog }) => {
    const highlighter = await createHighlighter()
    for (const page of contentCatalog.findBy({ family: 'page' })) {
      if (page.contents) page.contents = Buffer.from(highlightHtml(page.contents.toString(), highlighter))
    }
  })
}
