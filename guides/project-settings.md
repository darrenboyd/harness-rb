# Telling the harness about a project: `.harness.yml`

Each repository the harness works on has a `.harness.yml` on its default branch. The harness
reads it fresh before every run, and refuses any change of its own that touches it, so the
rules for a project change only through a pull request a person reviews.

A repository without one is not worked at all.

```yaml
# Run once in a fresh clone, before the checks.
setup: bundle install && bin/rails db:prepare

# What must pass before and after a change. Use the same commands as your CI.
checks:
  rspec: bundle exec rspec
  rubocop: bin/rubocop
  audit: bin/bundler-audit check

# Gems never to attempt, only report. Rails and its parts are always treated this way.
sensitive:
  - stripe

# Gems that always get a pull request of their own, never a place in the batch of routine updates.
alone:
  - pg

# What a green result does not tell a reviewer. Printed in every pull request.
not_verified:
  - Payments (the specs stub every call)
```

| Setting | Rules |
|---|---|
| `setup` | Required. One line, at most 300 characters. |
| `checks` | Required, at least one. Names are lowercase letters, digits and underscores. Each command is one line. |
| `sensitive` | Optional list of gem names. |
| `alone` | Optional list of gem names. Each must be a gem in the lockfile. |
| `not_verified` | Optional list of one-line notes, at most 200 characters each. |

Any other setting, or a value of the wrong shape, stops the project's work with a message.
Nothing is guessed.

- **The check named `audit`** is the advisory check. The harness supplies the advisory database,
  so leave out `--update`.
- **The commands run only inside a worker container,** which has Postgres available (the `PGHOST`,
  `PGUSER` and `PGPASSWORD` variables are set) and can reach rubygems.org and nothing else. A
  check that needs another service will fail there.
- **A cooldown** belongs in the project's `Gemfile`, where Bundler reads it too. With
  `source "https://rubygems.org", cooldown: 7`, the harness holds back releases newer than seven
  days, unless one fixes a known advisory.

What the harness *allows* a project (its budgets, its worker image) is not in this file. Those
belong to whoever runs the harness.
