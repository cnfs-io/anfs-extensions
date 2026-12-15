# ruby-ci

A repo's Ruby CI job, run on this machine in a throwaway Linux container: for each gem
directory, a frozen `bundle install`, `rspec` (when there is a `spec/`) and `bin/rubocop`.
It answers "will CI pass?" before you push.

It is a job, not a service: nothing to `pcm up`. `cnfs ci` is the usual way in; it reads
the Ruby version and the gem list from the repo's `.github/workflows/ci.yml`:

```sh
cnfs ci               # every gem in the CI matrix
cnfs ci iam cognito   # some of them
```

By hand:

```sh
RUBY_CI_SRC=~/spaces/cnfs/partitia/partitia RUBY_CI_TAG=4.0.7 \
  pcm run ruby-ci -- ruby-ci support iam
```

- The repo is mounted read-only and **cloned**, so only committed work is tested, as in CI.
- `CI=true`, as on GitHub Actions: a dummy app's `config.eager_load = ENV["CI"].present?`
  eager-loads every `app/` file during `rspec`, so a file no spec touches still has to load
  (what `rails zeitwerk:check` checks).
- Installed gems are kept in `~/.local/share/pcm/volumes/ruby-ci/bundle-<ruby>/`, so a second run
  downloads nothing. `pcm remove ruby-ci` deletes them.
- Output: one row per gem (`DIR STATUS SPECS LINT`, tab-separated) on stdout; progress and the
  tail of anything that failed on stderr; exit 1 if anything failed.
