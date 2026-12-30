# cnfs-io/anfs-extensions

cnfs's public anfs source (README.md): the resources cnfs publishes. It is cnfs's: worked on only
by cnfs's spaces (cnfs/technical), its items in cnfs's document store, never another organisation's (a
space works only in its organisation's repositories: summit, anfs-kb17o). Work another
organisation needs here reaches cnfs as a report or a request, never as commits.

- **Layout and rules** are anfs's (anfs-io/system's AGENTS.md: packages, layering, hooks, declared
  software, "Writing a tool"); this repository follows them as anfs's own extensions do.
- **Addresses**: `cnfs/<name>`; a dependency on anfs's is `anfs/<name>` (or bare, resolving here
  first, then lower); nothing of anfs's may depend on a resource here.
- **Public**: no secret, host, address or personal detail is ever committed: secrets are fnox
  references, a machine's values its own `*.local.env`.
- **Tests**: a package's own, `bats packages/<name>/tests </dev/null`, in a temp HOME; a tool's
  `anfs tool validate <package>`.
- **History**: split from cnfs-io/.anfs (packages/, containers/, skills/) with its history (git filter-repo, 2026-12-30, talc anfs-xd0jk); cnfs-io/.anfs keeps the organisation (organization.yml, spaces/).
