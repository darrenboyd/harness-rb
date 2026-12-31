# harness

A working example of an orchestrator for AI coding agents: software that finds work in your
repositories, has it done in a sealed container, checks the result, and opens a pull request
for a person to merge.

It is here to show how one is built. Its author uses it every day, on Rails apps, where it keeps
the gems up to date. You could run it, but the more useful thing to take from it is the design,
for building one that fits your own team.

It is built so that the thing doing the work is never the thing you have to trust. It never
merges anything.

## How it works

```
 detector ──▶ dispatcher ──▶ worker ──▶ gate ──▶ pull request ──▶ your CI ──▶ you merge
     ▲             │            │         │                                      │
     │             └────────────┴─────────┴──▶ record                            │
     └───────────────────────────────────────────────────────────────────────────┘
```

| Part | What it does |
|---|---|
| **Detector** | Finds what could be done, and notices when you merge something. Plain code, no model. |
| **Dispatcher** | Decides what happens next, by fixed rules, within budgets and limits. |
| **Worker** | Makes the change in a sealed container and runs your project's checks. If that breaks one, a model gets one bounded try at a repair. |
| **Gate** | Checks the result against the rules, then opens the pull request. A worker never holds a key that can push. |
| **Record** | Keeps what happened, why and what it cost, and shows it on pages you can read. |

The parts are general. A **playbook** says how one kind of work is done. There is one so far, for
gem upgrades, and it sorts them by risk:

| Tier | What | Result |
|---|---|---|
| 0 | Patch to a development or test gem | In the project's one pull request of routine upgrades |
| 1 | Patch to a runtime gem, or minor to a development or test gem | In the same pull request |
| 2 | Minor to a runtime gem, any major, anything fixing an advisory | Draft pull request |
| 3 | Rails, and the gems your project calls sensitive | Reported, never attempted |

The [playbook's own page](playbooks/gems/README.md) has every rule, and the history of updates done
by hand that the rules were tried against.

**[Read the architecture](guides/architecture.md)** for what each part hands to the next, one
upgrade followed from start to finish, and where each part is in the code.

## What you are trusting

Assume the worker is hostile: it runs code from the internet, and sometimes an agent that has
read text from the internet.

- **A worker holds no credential of any kind.** It gets a copy of the repository. For a repair,
  its calls to the model go through a proxy that adds the key.
- **A worker can reach two things:** the gem index, to read, and for a repair the model's API,
  through proxies that see and log every request.
- **A worker runs under a Docker daemon owned by an unprivileged user,** not the machine's own.
- **The agent's report is a claim.** The evidence is the checks run by code it doesn't control,
  and above all your own CI on the pull request.
- **The pages hold no credential.** The process that can push and spend doesn't listen on the
  network.
- **Every run has a spending limit and a time limit,** every project a monthly budget, and there
  is a switch that stops everything: `bin/rails harness:stop`.

What you can't check from outside is that the trusted code does what this says. It is small.
[Where the code is](guides/architecture.md#where-the-code-is) says which files to read.

Protect your default branch. The GitHub App's permission would let it push to an unprotected one.
The harness never does, but that should be GitHub's rule and not only its own.

## Guides

- [Architecture](guides/architecture.md): the parts, and why they are separate
- [Running it yourself](guides/running-it.md), which leads to the
  [GitHub App](guides/github-app.md), the [worker machine](guides/worker-machine.md),
  [project settings](guides/project-settings.md) and [deploying](guides/deploying.md)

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
