# harness

Runs unattended maintenance work on your repositories and opens pull requests for a person to
merge. It is built so that the thing doing the work is never the thing you have to trust.

Today it does one job: it keeps the gems of Rails apps up to date. Each day it finds what can
move, tries it in a sandbox, runs your project's own checks before and after, and opens a pull
request with the evidence. Most upgrades need no AI at all. When one breaks your checks, it
gives an AI agent a bounded chance to repair the app, and checks what the agent did.

**Status:** early. It works on its author's projects, and it is one person's work. It never
merges anything.

## How it works

```
 detect ──▶ decide ──▶ attempt ──▶ (repair) ──▶ guards ──▶ pull request ──▶ you
 what can   rules, no  in a closed  an agent,    trusted    draft if it's    read it,
 move       model      container    only if the  code reads risky            merge it
                                    checks broke the diff
```

1. **Detect.** In a container, work out which gems are behind and which can move, honouring your
   Gemfile, every other gem's requirements and Bundler's cooldown.
2. **Decide.** Fixed rules give each upgrade a risk tier. No model is asked.

   | Tier | What | Result |
   |---|---|---|
   | 0 | Patch to a development or test gem | Pull request |
   | 1 | Patch to a runtime gem, or minor to a development or test gem | Pull request |
   | 2 | Minor to a runtime gem, any major, anything fixing an advisory | Draft pull request |
   | 3 | Rails, and the gems your project calls sensitive | Reported, never attempted |

3. **Attempt.** In a fresh container: set the project up, run its checks, move the gem, run them
   again.
4. **Repair,** only if the checks broke. Claude Code runs in that container with a spending limit
   and a time limit, and is told to fix the app without touching its tests.
5. **Guard.** Code outside the container reads the diff. It refuses a change to specs, CI or
   tooling, a gem that moved without a reason, or an agent whose account of its work doesn't
   match the record.
6. **Propose.** Code outside the container pushes a `harness/` branch and opens the pull request,
   with what moved, the tier, the checks before and after, and what they don't cover.

After that it keeps its open pull requests true: it brings a branch up to date when main moves,
redoes the work when what moved could matter, and closes a pull request main has overtaken. It
does this every day, and a few minutes after you merge or close one.

## What you are trusting

Assume the worker is hostile: it runs code from the internet, and sometimes an agent that has
read text from the internet.

- **A worker holds no credential that can push.** It gets a copy of the repository and, for a
  repair, an API key of its own with its own spending limit.
- **A worker can reach two things:** the gem index and the model's API, through a proxy that logs
  every request.
- **A worker runs under a Docker daemon owned by an unprivileged user,** not the machine's own.
- **The agent's report is a claim.** The evidence is the checks run by code it doesn't control,
  and above all your own CI on the pull request.
- **The pages hold no credential.** The process that can push and spend doesn't listen on the
  network.
- **Every run has a spending limit and a time limit,** every project a monthly budget, and there
  is a switch that stops everything: `bin/rails harness:stop`.

What you can't check from outside is that the trusted code does what this says. It is small and
in three places, so read it: `control/` (what talks to GitHub), `jobs/gems/` (the rules and
guards) and `worker/` (what starts a container).

Protect your default branch. The GitHub App's permission would let it push to an unprotected one.
The harness never does, but that should be GitHub's rule and not only its own.

## What you need

- A GitHub account or organization where you can create a GitHub App.
- A Linux machine with sudo, for the workers. It can be the machine the harness runs on.
- An Anthropic API key used for nothing else, in a workspace with a spending limit. It is only
  used for repairs.
- To run the harness: the Ruby in `.ruby-version`; Postgres, with a role of your own that can
  create databases; and the `docker` (with buildx), `ssh`, `git` and `python3` commands. On
  Ubuntu, building the gems also needs `build-essential libpq-dev libyaml-dev`.
- Projects that are Rails apps using Bundler and Postgres, with tests and CI worth trusting. The
  harness is only as good as the checks it runs.

## Set it up

The order matters: each step is checked by a later one.

1. **Install the harness.**

       git clone <this repository> harness-rb && cd harness-rb
       cp .envrc.example .envrc      # filled in as you go; load it with direnv, or source it
       bin/setup --skip-server

2. **[Create its GitHub App](guides/github-app.md)** and choose the repositories it may work on:

       control/create-github-app

3. **[Prepare a worker machine](guides/worker-machine.md).** It ends with `worker/check-machine`,
   which must pass.

4. **[Add a `.harness.yml`](guides/project-settings.md)** to each project, saying how to set it
   up and check it, and merge it to the default branch.
5. **Build each project's worker image,** at the Ruby version it runs on:

       worker/build-image shop 3.4.7

6. **Enrol the project,** with its limits in dollars. This checks everything above and says what
   is missing:

       bin/rails harness:enrol REPO=acme/shop RUN=0.50 MONTH=5

7. **See what it would do,** then let it do a little:

       DRY=1 bin/rails harness:gems                      # decides, and changes nothing
       PUSH=1 MAX=1 PROJECT=shop bin/rails harness:gems  # at most one upgrade, with its pull request

8. **Look at the pages.** `bin/rails harness:user EMAIL=you@example.com` makes an account, and
   `bin/dev` serves them on port 3000.

To have it run every day by itself, [deploy it](guides/deploying.md).

## Day to day

| To | Do |
|---|---|
| See what was decided, and why | The Work page. Every job and run keeps its record. |
| Try parked work again | "Try again" on the Work page. Work that failed waits for a person. |
| Stop everything | `bin/rails harness:stop`, and `harness:resume` |
| See and change limits | The Budgets page; `bin/rails harness:budget PROJECT=shop RUN=0.50 MONTH=5` |
| Check every project again | `bin/rails harness:projects` |
| Stop working on a project | `bin/rails harness:unenrol PROJECT=shop` |
| Remove it from the worker machine | `worker/remove`, then ["Removing it"](guides/worker-machine.md#removing-it) |

Every command is listed by `bin/rails -T harness`.

## Limits worth knowing

- One kind of work (gem upgrades), one language (Ruby), one model provider (Anthropic).
- Two repositories with the same name under different owners can't both be enrolled.
- Workers have no CPU or memory limit, only a time limit.
- If your `.github/workflows` files change on main while one of its pull requests is open, what
  happens when it brings that branch up to date is untested.

## Working on it

`bin/ci` runs every check, and CI runs the same command. The tests need Postgres and nothing
else: no GitHub App, no worker machine and no API key.

## Licence

[MIT](LICENSE).
