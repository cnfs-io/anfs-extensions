# ruby-ci

A repo's Ruby CI job, run on this machine in a throwaway Linux container: for each gem
directory, a frozen `bundle install`, its tests (`rspec` when there is a `spec/`, else Minitest
when there is a `test/`: `bin/rails test`, or `bundle exec rake test` without `bin/rails`) and
`bin/rubocop`.
It answers "will CI pass?" before you push.

It is a job, not a service: nothing to `pcm up`. `cnfs ci` is the usual way in; it reads
the Ruby version and the gem list from the repo's `.github/workflows/ci.yml`:

```sh
cnfs ci               # every gem in the CI matrix
cnfs ci iam signin   # some of them
```

By hand:

```sh
RUBY_CI_SRC=~/spaces/cnfs/partitia/partitia RUBY_CI_TAG=4.0.7 \
  pcm run ruby-ci -- ruby-ci support iam
```

- The repo is mounted read-only and **cloned**, so only committed work is tested, as in CI. A
  worktree is cloned by `cnfs ci` first (its `.git` points outside it).
- A repo the workflow checks out beside it (appwork's `cnfs-io/partitia` at `.partitia`):
  `RUBY_CI_SIBLING` (a host checkout, mounted at `/sibling` and cloned) and
  `RUBY_CI_SIBLING_PATH`; its gems are linked into `.gems` as gem-local links them, with
  `RUBY_LOCAL_GEMS_HOME` pointing there. `RUBY_CI_BUNDLE_FROZEN` is the workflow's
  `BUNDLE_FROZEN`. `cnfs ci` sets all three from the workflow.
- `CI=true`, as on GitHub Actions: a dummy app's `config.eager_load = ENV["CI"].present?`
  eager-loads every `app/` file during the tests, so a file no test touches still has to load
  (what `rails zeitwerk:check` checks).
- Installed gems are kept in `~/.local/share/anfs/tools/pcm/volumes/ruby-ci/bundle-<ruby>/`, so a second run
  downloads nothing. `pcm remove ruby-ci` deletes them.
- Output: one row per gem (`DIR STATUS SPECS LINT`, tab-separated) on stdout; progress and the
  tail of anything that failed on stderr; exit 1 if anything failed.
