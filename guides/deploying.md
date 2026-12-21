# Deploying the harness

The harness is a Rails app run as two containers from one image. They are kept apart by what
each is given:

| | Web role | Job role |
|---|---|---|
| Runs | the pages (`bin/rails server`) | the schedule and the jobs (`bin/jobs`) |
| Listens on the network | yes | no |
| `/data` volume (run records) | read only | read and write |
| `DATABASE_URL`, `SECRET_KEY_BASE` | yes | yes |
| `HARNESS_GITHUB_APP_ID`, `HARNESS_GITHUB_APP_KEY_BASE64` | **no** | yes |
| `HARNESS_WORKER_API_KEY` | **no** | yes |
| `HARNESS_DOCKER_HOST`, `HARNESS_WORKER_KNOWN_HOSTS`, `HARNESS_WORKER_SSH_KEY_BASE64` | **no** | yes |

The role that can be reached can't push, spend or start a container. Keep it that way: giving
the web role a credential "to make it simpler" undoes the main thing this split is for.

[`config/deploy.example.yml`](../config/deploy.example.yml) and
[`.kamal/secrets.example`](../.kamal/secrets.example) are a starting point for
[Kamal](https://kamal-deploy.org). Any other way of running two containers works too.

## Steps

1. **Database.** Postgres, with a role that can create databases, or with all three databases made
   beforehand: the one `DATABASE_URL` names, and `harness_production_queue` and
   `harness_production_samples` on the same server. The web role creates and migrates the tables
   when it starts, and fills the [samples](running-it.md#the-samples) again.
2. **Copy the examples** to `config/deploy.yml` and `.kamal/secrets`, and fill them in. Git ignores
   both, so your addresses stay out of it.
3. **The worker machine's host key.** The job role connects to the worker machine over SSH and
   refuses a machine it doesn't know. Set `HARNESS_WORKER_KNOWN_HOSTS` in `config/deploy.yml` to
   the line this prints:

       ssh-keyscan -t ed25519 worker-machine

   Use the same name or address as in `HARNESS_DOCKER_HOST`, and compare the key with the one on
   the machine (`/etc/ssh/ssh_host_ed25519_key.pub`).
4. **Deploy:** `bin/kamal setup` the first time, `bin/kamal deploy` after that.
5. **Make an account.** No page opens without one:
   `bin/kamal app exec "bin/rails harness:user EMAIL=you@example.com"`.
6. **Enrol a project,** in the job role, which holds the credentials that checks need:
   `bin/kamal app exec --roles job "bin/rails harness:enrol REPO=acme/shop"`.

## Keeping your settings in a repository of their own

Kamal can read all of it from somewhere else, so your deployment can have its own private
history. In that copy of `deploy.yml`, say where the rest is, relative to where you run Kamal:

    secrets_path: ../my-deployment/secrets
    hooks_path: ../my-deployment/hooks

and name the file each time, from this directory:

    bin/kamal deploy -c ../my-deployment/deploy.yml

Kamal builds the image from the last commit here, not from the files as they are.

## Before anyone else can reach it

- Put HTTPS in front. Without it, passwords and session cookies would cross the network in the clear,
  so deployed, nobody is signed in over plain HTTP: the sign-in page asks for an `https://` address,
  a session cookie sent without it is ignored, and both cookies are marked secure. The open pages
  can still be read. `config/environments/production.rb` has the two lines that say so.
- The web process can write to the whole database. If it were taken over it could start the gem
  job, raise a project's budget or change the records. The job role works only the jobs it knows
  (`config/initializers/queued_jobs.rb`) and takes its settings from its own configuration, so
  the queue can't be used to run other code or to make a job do more. If what is left matters
  where you run it, keep it on a private network.

## When things run

The gem job runs once a day, at the time in `config/recurring.yml`, and whenever someone presses
"Run the gem job". It also runs for one project a few minutes after a person merges or closes one of
the harness's pull requests there, so that the others catch up. The harness finds that out by
asking GitHub every two minutes, so GitHub never needs to reach it. Only a production deployment opens pull requests by itself
(`scheduled_job_pushes` in `config/harness.yml`, which also sets how much one job may do). A deploy restarts the job role: a run in
progress is lost, and the next job clears it away and puts its work back.
