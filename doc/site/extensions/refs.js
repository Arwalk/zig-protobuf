'use strict'

// Chooses the versions of the published site, from the local repository that the playbook names.
//
// - A branch or tag is only built if it has the documentation: Antora stops on a ref without its
//   start path, and the old tags (up to v7.0.0) have none. Pushing a tag is the whole release step.
// - The branches are previews once a release exists, so the site opens on the latest release, or
//   on master before the first one.
// - Each version gets the attribute `git-ref`, its branch or tag, for `zig fetch` and links.
//
// Config: `exclude`, a list of branches and tags not to build, to step around a broken ref.

const { execFileSync } = require('node:child_process')
const path = require('node:path')

/** If `ref` has the file. */
function hasFile (repoDir, ref, file) {
  try {
    execFileSync('git', ['-C', repoDir, 'cat-file', '-e', `${ref}:${file}`], { stdio: 'ignore' })
    return true
  } catch {
    return false
  }
}

/**
 * The local branches among `branches`, and the tags that match `tagPatterns`, which have
 * `<startPath>/antora.yml` and are not in `exclude`.
 */
function selectRefs (repoDir, { branches, tagPatterns, startPath, exclude }) {
  const file = `${startPath}/antora.yml`
  const keep = (name, ref) => !exclude.includes(name) && hasFile(repoDir, ref, file)
  const tags = tagPatterns.length === 0
    ? []
    : execFileSync('git', ['-C', repoDir, 'tag', '--list', ...tagPatterns], { encoding: 'utf8' })
      .split('\n')
      .filter(Boolean)
  return {
    branches: branches.filter((name) => keep(name, `refs/heads/${name}`)),
    tags: tags.filter((name) => keep(name, `refs/tags/${name}`)),
  }
}

/** Sets the display version, the prerelease flag and `git-ref` of the component versions. */
function annotate (componentVersions) {
  const released = componentVersions.some(({ origins }) => origins[0].reftype === 'tag')
  for (const componentVersion of componentVersions) {
    const { reftype, refname } = componentVersion.origins[0]
    if (reftype === 'branch') {
      componentVersion.displayVersion = refname
      componentVersion.prerelease = released || refname !== 'master'
    }
    const asciidoc = componentVersion.asciidoc || {}
    componentVersion.asciidoc = { ...asciidoc, attributes: { ...asciidoc.attributes, 'git-ref': refname } }
  }
}

const list = (value) => (value == null ? [] : [].concat(value))

module.exports.selectRefs = selectRefs
module.exports.annotate = annotate

module.exports.register = function ({ config = {} } = {}) {
  const logger = this.getLogger('refs')
  const exclude = list(config.exclude)

  this.once('playbookBuilt', ({ playbook }) => {
    const sources = playbook.content.sources.map((source) => {
      const repoDir = path.resolve(playbook.dir, source.url)
      const selected = selectRefs(repoDir, {
        branches: list(source.branches),
        tagPatterns: list(source.tags),
        startPath: source.startPath,
        exclude,
      })
      logger.info(`building the branches [${selected.branches}] and the tags [${selected.tags}]`)
      return { ...source, ...selected }
    })
    this.updateVariables({ playbook: { ...playbook, content: { ...playbook.content, sources } } })
  })

  this.once('contentAggregated', ({ contentAggregate }) => annotate(contentAggregate))
}
