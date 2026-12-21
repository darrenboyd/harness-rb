# Running it yourself

This is written down so that the whole thing can be followed, and it works. But the harness fits its
author's projects: Rails apps on GitHub. For anything else, read
[the architecture](architecture.md) and build your own.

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

2. **[Create its GitHub App](github-app.md)** and choose the repositories it may work on:

       gate/create-github-app

3. **[Prepare a worker machine](worker-machine.md).** It ends with `worker/check-machine`,
   which must pass.

4. **[Add a `.harness.yml`](project-settings.md)** to each project, saying how to set it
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

To have it run every day by itself, [deploy it](deploying.md).

## Day to day

| To | Do |
|---|---|
| See what needs you, and what each part last did | The home page. |
| See what was decided, and why | The Work page, and the jobs listed on the home page. Every job and run keeps its record. |
| Try parked work again | "Try again" on the home page or the Work page. Work that failed waits for a person. |
| Stop everything | `bin/rails harness:stop`, and `harness:resume` |
| See and change limits | The Budgets page; `bin/rails harness:budget PROJECT=shop RUN=0.50 MONTH=5` |
| Check every project again | `bin/rails harness:projects` |
| Stop working on a project | `bin/rails harness:unenrol PROJECT=shop` |
| Choose what visitors see a project called | `bin/rails harness:public_name PROJECT=shop NAME="the shop"` |
| Fill the sample database again | `bin/rails harness:samples` |
| Remove it from the worker machine | `worker/remove`, then ["Removing it"](worker-machine.md#removing-it) |

Every command is listed by `bin/rails -T harness`.

## Who can read the pages

Anyone who can reach the pages can read the map, the five parts' pages, the work table and each
piece of work's story, without signing in. A visitor is shown a project's public name and never
its own, no link to GitHub, no button, and nothing a person typed or a tool printed. The pages for
a run, a job and the budgets need a person to sign in, and so does anything that changes anything.

A note at the top of each page tells a visitor what they are reading and what has been left out.
Set `HARNESS_ABOUT_URL` to add a link from it to wherever explains how the harness is built.

A page is private until its controller says `open_to_visitors`, and `spec/requests/visitors_spec.rb`
fails if a page answers a visitor without being listed there, or shows one a real name.

## The samples

A visitor can't open a run on a real project: its diff, its test output and what the model did
belong to that project. So the same pages also answer under `/samples`, where they read a second
database that holds only samples: an invented app and one job's work on it, written by hand in the
shape the harness really records. Anyone can read all of it, and every page says it is a sample.

The two are kept apart by where they are, not by a mark on a row:

- The harness never reads the sample database. Jobs, budgets and every count on the real pages
  can't include a sample, because it isn't in the tables they read.
- Only a path beginning `/samples` reads it, only for a request that reads, and only the pages
  listed as `reads` in `config/routes.rb` exist there.
- A sample run's files are in the code, in `samples/runs/`, not with the real runs' files.

`samples/shop.rb` is the samples, and `bin/rails harness:samples` empties the sample database and
fills it from that file. Deployed, the web role does so each time it starts. In development, run
`bin/rails db:prepare` once to make the database, then the command.
