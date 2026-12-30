# Playbook: gem upgrades

2026-12-28. Keeps a Rails project's gems up to date: the routine ones together in one pull request, the
rest one at a time, each tried by a plain `bundle update` and checked before a person sees it.
It never merges anything, never attempts Rails, and never lets a model choose what to upgrade or
how risky it is.

The routine batch was agreed and built on 2026-12-28. It has run by hand; no schedule has run
it yet.

## One piece of work

- **Is:** one gem moving to one version, as one pull request. Everything routine in a
  project is one piece: one pull request for all of it.
- **Belongs together:** a family (gems named alike that the lockfile links, such as the parts of
  rspec); and every fix for an advisory, since none passes the advisory check without the others.
  A group is as risky as its riskiest member.
- **Target:** the newest version bundler's resolver will reach, given the `Gemfile`, every other
  gem and the cooldown. One pull request per gem at a time.
- **Read by:** whoever reviews the project's pull requests.
- **Key:** the gem's name and target version. A newer version is a new piece. A batch
  has no key of its own: it answers the keys of its members.
- **Done right means:** the project's own checks pass before and after, only `Gemfile.lock`
  changed, every planned gem moved forward and no further than its target, and every other gem
  that moved is tied to a planned one.

## What the history showed

One project, 39 updates by hand in two and a half years: a sitting every two to six weeks,
moving 817 gems, patches and minors together. Three went wrong that anyone can still see: a
major version of json pinned back the same day; a minor step in a runtime gem that needed a
stylesheet changed; and a set of majors that needed views changed. No patch-level move ever
needed another file changed.

One gem per pull request then cost about 63 reviews for 70 gems in 24 days, and the owner went
back to updating by hand. That is what the batch is for.

## Found by

- **Reads:** the `Gemfile` and lockfile; `bundle outdated`, plain and `--strict`; the advisory
  database, put in place by trusted code; **from outside:** release dates from rubygems.org.
- **Facts:** name, installed and target versions, patch/minor/major, which groups load it,
  whether the `Gemfile` names it, how old the target is, what holds it back, its advisories, its
  family.
- **Waits:** the cooldown in the project's `Gemfile`, in days. A fix for an advisory may skip it.
- **Runs in a worker,** because reading a `Gemfile` runs it. So what it finds is a container's
  word, and trusted code checks all it can before anything is decided (`check_detection.rb`):
  - **Found out again, and the detector's version thrown away:** the cooldown (the `Gemfile`'s
    text), each gem's advisories (the advisory database), the target's release date
    (rubygems.org), the size of the step, the key, the time.
  - **Must agree, or the whole detection is refused:** every gem is in the lockfile at the
    version given; a target is a newer release that rubygems.org lists; no gem with an advisory
    is left out, and its target fixes it; only such a fix is younger than the cooldown.
  - **Still the detector's word,** because only running the `Gemfile` can say: which groups load
    a gem, what the `Gemfile` requires, and which version bundler would accept. A detector that
    lied about groups could make a minor step in a runtime gem routine, and no more: a major
    step, an advisory, Rails and the `sensitive` list don't depend on it. One that lied about
    a target could name another real, old-enough, newer release, which the checks and CI still
    judge.

## Tiers

| Facts | Outcome | Why |
|---|---|---|
| Patch to any gem; minor to a gem only development or test loads | Proposed, ready. In the project's batch, unless the gem is on `alone` | Never went wrong in the history |
| Minor to a runtime gem; any major; anything with an advisory | Proposed, flagged: its own draft | Where every past problem was |
| Rails and its parts; a gem on the project's `sensitive` list | Reported only | Green checks say too little |
| Held by the cooldown, the `Gemfile` or another gem | Nothing, and the reason shown | It can't move yet |

Only the `development` and `test` groups count as "only development or test loads". A gem in
any other group, or in none, is treated as a runtime gem.

A family joins the batch only if every member is routine. Otherwise it stays one separate pull
request.

**Order:** finish what is open first; then advisory fixes, which ignore the cap; then lowest
tier first. At most three harness pull requests open per project. A batch counts as one.

**Tried again when:** bundler wouldn't move it: asked again after a week. It broke, was
refused or timed out: parked until a person asks for a retry. A person closed its pull request:
that version is never proposed again. Closing a batch turns nothing down; the next
one waits a week.

**A report goes:** on the project's work page. It doesn't count against the cap.

## Tried by

- **Command:** `bundle update --conservative <gems>`, on a fresh clone in a worker container.
- **Plan:** each named gem from its installed version to at most its target, in `Gemfile.lock`.
- **If the checks fail before:** stop. Main is already red.
- **If the checks fail after:** a single gem or a family goes to a model to repair. A
  batch never does: it is dropped and its gems are tried one at a time, each handled as a single
  gem is. One that passes alone gets its own pull request; it doesn't go back into a batch.

## If the plain command isn't enough

- **The model is told:** this upgrade broke these checks; make it work by changing the
  application. The task is written by `repair_task.rb`, the same form every time.
- **May touch:** `app/`, `lib/`, `config/` and the lockfile.
- **Must stop when:** the fix isn't clear, needs a decision the owner should make, or would mean
  changing a spec.
- **Limits:** 40 minutes, and a spending allowance per run, both kept from outside it.
- Changelogs are fetched from outside. They reach the model fenced off and labelled as
  information, never instruction.

## The change

- **May touch:** `Gemfile.lock`. A repair may also touch `app/`, `lib/` and `config/`. Never
  specs, CI, `bin/`, the linter's settings or `.harness.yml`, and never a link or a submodule.
- **What changed is read by the gate, not by the worker:** the worker's diff is applied to the
  gate's own clean copy, and the gate's git says which files differ and what the lockfile
  became. A diff that doesn't apply is a refusal.
- **Expected alongside the plan:** gems a planned one requires, and gems that depend on a
  planned one. Anything else that moved is a refusal.
- **Never, whatever requires it:** Rails, its parts, or a gem on the project's `sensitive` list.
  An upgrade that can only be made by moving one of those is refused and left for a person.
- **Read from the lockfile, not taken on trust:** how big each step was. A gem let through at a
  low tier as a patch that moved by more is a refusal. A gem locked for several platforms is
  judged by the furthest any of them went, and must end at one version on all of them.
- **Lines of a gem that didn't move:** its requirements and its checksum stay as they were.
- **Raises the tier once seen:** a required gem moved by more than a patch; a dependent gem
  had to move; a model changed application code. A batch raised this way opens as a draft
  and says why.
- **The pull request says:** what moves from which version to which, then the tier and its
  reasons, what changed, the checks before and after, what a green result doesn't verify, and how
  it was made. All of it is written by code. A model's words appear once, as a claim. They, and
  any other text that came through a container (an advisory's title, a check's output), are
  shown only as code, where nothing renders and no hidden line can be forged. A name or version
  that doesn't look like one refuses the run.
  A table of every gem, runtime gems first.
- **If main moves:** the pull request is brought up to date, or done again where main's change
  could matter; closed if main already has it. **If a newer version becomes the target,** the
  pull request is closed with a note saying which, and the newer one is proposed in its place
  first. It is closed only in a job that works on the newer one: while the cap, the batch or
  the job's allowance holds the newer one back, the older one stays open. **If another routine gem appears,** the
  batch is done again to include it. A branch someone else has pushed to is always left alone.

## Tried on the history

Of the 817 gems in those 39 updates: 419 would have gone in a batch, 151 as their own drafts
for a minor runtime step, 26 as drafts for a major, and 221 were Rails, reported only. 36 of the
39 sittings would have had a batch.

- **json 2 to 3, pinned back the same day:** a major, so its own draft.
- **A minor runtime step that needed a stylesheet changed:** its own draft.
- **Rails is a quarter of the work** and stays by hand. Seventeen of the sittings moved it.

The table behind these counts is one private project's history and isn't published. It can't
show whether any batch would have failed its checks: nothing ran them then.

## Settings

In the project's `.harness.yml`, read from its main branch: `sensitive` (never attempted) and
`alone` (always its own pull request).

## Not connected yet

Nothing. Not yet seen for real: a batch done again to take in another gem, a batch that breaks
a check, and a batch a person closed.

## What would earn less supervision

Not yet agreed. Nothing merges unattended today. A first step worth considering: batches whose
gems are all development or test only, once the record shows twenty batches merged unchanged
and none undone. The owner decides.
