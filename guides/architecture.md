# Architecture

A model that can use tools can change code. This is about everything around it that lets that
happen while nobody is watching: deciding what to do, keeping it contained, checking the result,
and being able to say afterwards what happened.

## The map

The **detector** finds work, the **dispatcher** decides what to do next, a **worker** does it in
a sealed container, the **gate** checks the result and opens a pull request, and the **record**
shows what happened.

```
 detector ──▶ dispatcher ──▶ worker ──▶ gate ──▶ pull request ──▶ your CI ──▶ you merge
     ▲             │            │         │                                      │
     │             └────────────┴─────────┴──▶ record                            │
     └───────────────────────────────────────────────────────────────────────────┘
```

| Part | Responsible for | Hands on | Must never |
|---|---|---|---|
| Detector | Noticing what could be done | A list of facts | Decide what to do about them |
| Dispatcher | Choosing what happens next, within the limits | One piece of work | Do the work itself |
| Worker | Making the change and running the checks | A diff, and a claim about it | Hold a key that can push |
| Gate | Checking the diff against the rules, and proposing it | A pull request | Take the worker's word for it |
| Record | Keeping what happened, why and what it cost | Pages a person can read | Change anything on GitHub |

Your CI and the person who merges aren't parts of the harness. That is deliberate: the last two
checks belong to someone else.

### Detector

It answers "is there anything to do?" with ordinary code, because most days the answer is no
and that answer should be free. It notices two kinds of thing:

- **Something could change.** Once a day, a script in a container lists the gems that could move,
  with the facts needed to decide about each one.
- **A person acted.** Every two minutes it looks for pull requests someone has merged or closed,
  since the others may then need to catch up.

### Dispatcher

It turns facts into at most a few pieces of work. Fixed rules give each candidate a **tier**,
from 0 (hardly any risk) to 3 (only report it). It also looks at what was tried before and which
pull requests are open. Then it starts a **run**: one try at one piece of work.

It is also what makes it safe to leave alone:

- Every step has a time limit, enforced from outside the step.
- A run that could spend money starts only if the budget has room for the most it could cost.
- A run holds its project for a limited time, called a lease. If the process dies, the lease runs
  out, and the next job clears up and puts the work back.
- One switch stops everything.

### Worker

It gets a fresh copy of the repository in a container made for this run. It runs the project's
checks, makes the change, and runs them again. If they already fail on the main branch, it
stops there, so an old failure is never blamed on the change.

Most runs use no model. If the change breaks a check, a second run hands it to Claude Code with a
spending limit and a time limit. Then what comes back is a diff and a **claim**: the model's own
account of what it did.

Treat the worker as hostile. It runs code from the internet, and sometimes a model that has read
text from the internet.

A worker that repairs has all three things that are dangerous together: the project's code,
text written by strangers, and a way out. The code and the text can't be taken away, so the
ways out are kept few and narrow:

- **The gem registry** can be read and not written to. The proxy sees each request and passes
  on only reads, so a worker can install a gem and can't publish one.
- **The model's API** is reached only during a repair, through a proxy that holds the key. The
  worker holds none. The proxy passes on only message calls, drops whatever key a request came
  with and adds the harness's own. So a worker can't leak the key, and can't use someone
  else's to send them what it has read: what it sends reaches only the harness's own account.
- **Its summary** reaches the pull request as a short piece of code, in the project's own
  repository, where everyone who can read it can already read the code.
- **Text from outside** (a changelog, a check's output) is given to the model between markers
  it can't close from inside.

### Gate

It reads what the worker left behind, from outside the container. It asks whether the change is
the one that was planned and nothing else: only the allowed files, no test or CI file, every gem
that moved accounted for. It compares the model's claim with the diff. It can raise the tier and never
lower it.

If everything holds, it rebuilds the change on a clean copy and opens the pull request, which is
a draft from tier 2 up. Code writes every word. If anything doesn't hold, nothing is pushed and
the work waits for a person.

### Record

Every job keeps what was decided for every candidate, including the decision to do nothing. Every
run keeps its plan, its diff, the output of its checks, what a model did and what it cost, and
which version of the rules it ran under. Later it adds what CI said and whether the change was
merged, edited or undone.

That last part answers the question that matters: has this kind of work earned less supervision?

## One upgrade, start to finish

1. **Detector:** in the project `shop`, `puma` is at 8.1.2 and could move to 8.1.3.
2. **Dispatcher:** a patch to a gem the app uses when running, so tier 1, which makes it routine.
   Routine upgrades go together as the project's batch. Nothing is open for it and it hasn't
   been tried. Start a run for `puma` and whatever else is routine today.
3. **Worker:** the checks pass, the gems move, the checks pass again. No model was needed.
4. **Gate:** only `Gemfile.lock` changed, and only the planned gems in it, each by the size of
   step the plan named. Push a branch, open the pull request.
5. **Your CI** runs the checks again on a machine the worker never touched, and **you** merge it.
6. **Detector:** a pull request was merged. The **dispatcher** starts a job, which brings the
   others up to date.

Had the checks failed at step 3, a second run would have given a model one try at repairing the
app. The gate would treat that as tier 2 if it changed application code, and open a draft.

## Who holds what

The harness runs as two processes, and the work runs in containers.

| | Can be reached from the network | GitHub key | Model key | Can start containers |
|---|---|---|---|---|
| The pages | yes | no | no | no |
| The jobs: dispatcher and gate | no | yes | yes | yes |
| A worker | no | no | no | no |

So taking over a worker gets you a copy of the code and the chance to propose a bad diff, which the
gate, CI and a person then see. During a repair it also lets you spend on the model, through
the proxy that holds the key, up to that key's own spending limit and the run's time limit.

## How the parts talk

- The dispatcher runs each step as a **separate program**, so it can be killed when its time is up.
- A step leaves its results as files in the **run's own directory**, and the next step reads them.
- What has been decided and done is in the **database**. The pages read it. They can ask for a
  job or for another try, but not change what a job may do.
- What became of a pull request is read from **GitHub**, which is the only place that knows.
  A pull request counts as the harness's only if GitHub says its bot opened it, from a
  `harness/` branch of the same repository. The branch name alone is something anyone can copy.

## Playbooks

The five parts are general. A **playbook** says how one kind of work is done, by answering one
question for each of the first four:

| For the | The playbook says | In `playbooks/gems/` |
|---|---|---|
| Detector | How is this work found? | `detect`, `detector.rb` |
| Dispatcher | How risky is it, what goes first, and what goes together? | `tier.rb`, `decide.rb`, `family.rb` |
| Worker | How is it tried, and what is a model told if it breaks? | `attempt`, `repair`, `repair_task.rb` |
| Gate | What may this change touch, and what does the pull request say? | `guards.rb`, `proposal.rb` |

Gem upgrades are the only one so far. For a different team, the playbooks are most of what would
change.

## Where the code is

| Folder | Holds |
|---|---|
| `app/` | The dispatcher and the record: a Rails app, with the pages |
| `playbooks/gems/` | Everything particular to gem upgrades |
| `worker/` | What builds, starts and removes containers, and what an agent is told |
| `gate/` | What holds the GitHub key: reading pull requests and CI, and proposing |

The detector has no folder of its own: what it looks for belongs to a playbook, and noticing a
merge is a few lines in the app.

| Part | Start reading at |
|---|---|
| Detector | `playbooks/gems/detect`, `playbooks/gems/detector.rb`, `app/models/pull_changes.rb` |
| Dispatcher | `app/models/gem_job.rb`, `run.rb`, `work_item.rb`, `budget.rb`, `kill_switch.rb`; `playbooks/gems/decide.rb` |
| Worker | `worker/`, `playbooks/gems/attempt`, `playbooks/gems/repair` |
| Gate | `gate/read-change`, `gate/guard`, `gate/propose`, `gate/github_app.rb`, `gate/pulls.rb`; `playbooks/gems/guards.rb` |
| Record | `app/views`, `app/models/job_record.rb`, `run_event.rb`, `track_record.rb`; the files under `runs/` |

## Where the map is simpler than the truth

- **The dispatcher and the gate share a process,** so both could reach the GitHub key. Only the
  pages and the workers are really kept away from it. A stricter design would give the gate a
  process of its own.
- **The dispatcher acts on GitHub in two small ways.** It closes a pull request when main already
  has what it proposes, and merges main into one that main's changes can't affect.
- **The worker's checks are run by the harness, but inside the worker.** After a repair, that is a
  container a model has had the run of. It is why CI counts for more.
