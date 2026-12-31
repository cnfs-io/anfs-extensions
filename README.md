# anfs-extensions (cnfs)

cnfs's public anfs source: the resources it publishes (the cnfs CLI, its containers, blueprint and skill), for anyone to install. It is
`cnfs-io/anfs-extensions`, the standard name of an organisation's public package repository (talc,
anfs-xd0jk); cnfs's private `.anfs` holds the organisation itself (its spaces, its people), never
what is published here. Its resources are `cnfs/<name>` (an address names the organisation, never
the source), cloned at `~/.local/share/anfs/sources/cnfs/extensions`.

```
packages/<name>/     ppm: package.yml, home/ (linked into $HOME), install.sh, tests/
containers/<name>/   pcm: compose.yml, .env.schema, README
blueprints/<name>/   pim: blueprint.yml, <provider>/main.tf and its tests/ (bats tests/blueprints.bats)
skills/<name>/       psm: SKILL.md
```

## Install

```sh
anfs source create cnfs/extensions anfs-extensions   # until anfs knows the name by itself
anfs source pull cnfs/extensions
ppm install cnfs/<name>                              # pcm, psm for the containers and the skill
```

These resources build on anfs's own (`anfs/<name>`, from anfs-io's sources, which every machine
has): a dependency resolves in its dependent's organisation or a lower one, so a resource here may
depend on anfs's, never the other way.

| Package | What it is |
| --- | --- |
| cli | cnfs: make, serve and check Rails apps and engines on Partitia (the `cnfs` CLI; depends on rails) |
| rails | Rails, its gems and the templates rails new and cnfs use (~/.config/rails) |

| Container | What it is |
| --- | --- |
| [gemstash](containers/gemstash/README.md) | RubyGems caching mirror and private gem server |
| [ruby-ci](containers/ruby-ci/README.md) | A repo's Ruby CI job, run on this machine in a throwaway Linux container |

| Blueprint | What it makes |
| --- | --- |
| [server](blueprints/server/blueprint.yml) | A Linux virtual machine at a stable address: HTTP and HTTPS open, SSH to the networks named (AWS, RWS) |

| Skill | What it is |
| --- | --- |
| [cnfs-audit](skills/cnfs-audit/SKILL.md) | Audit a CNFS repo |
