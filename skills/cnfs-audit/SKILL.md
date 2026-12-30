---
name: cnfs-audit
description: >
  Audit a CNFS repo (partitia, appwork, an app, the cnfs CLI) with ponytail-audit,
  framed for what the repo is: a framework family judged as a library, an app judged
  for its own load. Checks findings against the chorus backlog, files them as items and
  attaches the report. Use for "audit partitia", "audit appwork", "cnfs audit skill",
  /cnfs-audit. Not `cnfs audit` (the CLI's Brakeman and bundler-audit run).
---

A frame around the `ponytail-audit` skill: it does the audit, this says how to judge
a CNFS repo and what to do with the result. Read `ponytail-audit`'s SKILL.md and follow
it, with the rules below on top. Where they disagree, these win.

## 1. Know what the repo is

Read the repo's "For reviewers" section first (README.md or AGENTS.md); it says what
the repo is, who consumes it, the load to assume, what is meant to be overridable and
which decisions look like gaps but aren't. No such section: say so in `Not checked:` and
use the table.

| Repo | What it is | Judge it as |
|---|---|---|
| partitia | six gems every CNFS app is built on | a library for many apps |
| appwork | business engines (crm, chatter, gtd) apps mount | a library for many apps |
| an app (testbed, LGAT's) | one product | that product, at its load |
| cnfs CLI (cnfs-io/anfs-extensions, packages/rails) | a developer tool | one developer's machine |

The design decisions live in the docs repo (`~/spaces/cnfs/cnfs-dev/docs`):
`units/<unit>.md` has each unit's decisions (support.md D1-D10 for the family), and
earlier reviews are attached as `units/<unit>.review-*.md`.

## 2. Judging a library

- A default an app can override (config, ENV, credentials, a seam, an extension
  point) is not a defect. Report it only when the default is unsafe for most apps, or
  fails silently; otherwise at most "Nice to have: document the setting".
- One product's needs (a school behind one NAT address, a tenant count) are that app's
  config, not the family's default. Name the setting instead of changing the default.
- Assume the load of the busiest likely consumer: many tenants, several Puma workers
  with threads, job processes. Rank by what breaks for every consumer.
- Cross-tenant leaks, auth, data writes and shared process state are where a mistake
  costs most: trace those first, across two tenants and two threads.
- A recorded decision is not a finding. Disagreeing with one is a separate note at the
  end, with the decision's id.

## 3. Prove, then rank

- Prove a Must fix with a throwaway test or script in the session's scratchpad, never
  in the repo. Say per finding: **proven** (how) or **judgement**.
- Run the suites with `cnfs test -r` (Ruby per the repo's mise.toml, RUBYLIB unset).
  Never touch a real `development.sqlite3`; never port 3000.
- Wait on background commands through the tool's completion notice, never an
  `until ! pgrep` loop (it matches itself and never ends).

## 4. Check the backlog

Before reporting, `chorus list --unit <unit>` and grep the items for the code involved.
A finding an item already covers is listed as "known: cnfs-xxxx", not as new.

## 5. Deliver

- Save the report to the docs repo as `units/<unit>.review-audit-<date>.md`.
- File each new finding as an item: `chorus new item --kind bug|task --unit <unit>
  "<title, at most 100 characters>"`, with one line linking the report and the finding's
  number.
- `chorus units sync`, `chorus lint` clean, and commit only your paths with
  `git commit --only`.
- Change no code in the audited repo: fixing is a separate, approved step.

Reply with the findings grouped as ponytail-audit says, each marked proven or
judgement and with its item id, then the verdict.
