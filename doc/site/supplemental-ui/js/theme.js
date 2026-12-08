// The light and dark themes of the site. The page follows the theme of the system, unless the
// reader chose the other one with the button of the header: the choice is stored, and an inline
// script of the head (partials/head-scripts.hbs) applies it before the page shows.
;(function () {
  'use strict'

  var KEY = 'zig-protobuf-theme'

  /** The theme of a page, from the stored choice and the theme of the system. */
  function themeFor (stored, systemDark) {
    if (stored === 'dark' || stored === 'light') return stored
    return systemDark ? 'dark' : 'light'
  }

  /** The theme after a click, and the choice to store: none when it is the theme of the system. */
  function nextChoice (current, systemDark) {
    var theme = current === 'dark' ? 'light' : 'dark'
    return { theme: theme, stored: (theme === 'dark') === systemDark ? null : theme }
  }

  window.zigProtobufTheme = { themeFor: themeFor, nextChoice: nextChoice }

  function read () {
    try {
      return window.localStorage.getItem(KEY)
    } catch (e) {
      return null
    }
  }

  function write (value) {
    try {
      if (value) window.localStorage.setItem(KEY, value)
      else window.localStorage.removeItem(KEY)
    } catch (e) {}
  }

  var media = window.matchMedia ? window.matchMedia('(prefers-color-scheme: dark)') : null
  var systemDark = function () { return !!(media && media.matches) }
  var root = document.documentElement
  var button = document.getElementById('theme-toggle')
  if (!button) return

  function current () {
    return themeFor(root.getAttribute('data-theme') || read(), systemDark())
  }

  function label () {
    var next = current() === 'dark' ? 'light' : 'dark'
    button.setAttribute('aria-label', 'Switch to ' + next + ' theme')
    button.setAttribute('title', 'Switch to ' + next + ' theme')
    button.setAttribute('data-next', next)
  }

  /** Shows the theme of `stored`, or of the system if it is null. */
  function show (stored) {
    if (stored === 'dark' || stored === 'light') root.setAttribute('data-theme', stored)
    else root.removeAttribute('data-theme')
    label()
  }

  button.addEventListener('click', function () {
    var choice = nextChoice(current(), systemDark())
    write(choice.stored)
    show(choice.stored)
  })
  if (media && media.addEventListener) media.addEventListener('change', label)
  // Safari before 14.
  else if (media && media.addListener) media.addListener(label)
  // A choice made in another tab, or after this page was left: a page that Back shows again comes
  // from the cache of the browser, without the head script.
  window.addEventListener('storage', function (event) {
    if (event.key === KEY) show(read())
  })
  window.addEventListener('pageshow', function (event) {
    if (event.persisted) show(read())
  })

  label()
  button.hidden = false
})()
