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
| `HARNESS_DOCKER_HOST`, `HARNESS_WORKER_SSH_KEY_BASE64` | **no** | yes |

The role that can be reached can't push, spend or start a container. Keep it that way: giving
the web role a credential "to make it simpler" undoes the main thing this split is for.

[`config/deploy.example.yml`](../config/deploy.example.yml) and
[`.kamal/secrets.example`](../.kamal/secrets.example) are a starting point for
[Kamal](https://kamal-deploy.org). Any other way of running two containers works too.

## Steps

1. **Database.** Postgres, with a role that can create databases, or with both databases made
   beforehand: the one `DATABASE_URL` names, and `harness_production_queue` on the same server.
   The web role creates and migrates the tables when it starts.
2. **The worker machine's host key.** The job role connects to the worker machine over SSH and
   refuses a machine it doesn't know:

       ssh-keyscan -t ed25519 worker-machine > config/worker_known_hosts

   Use the same name or address as in `HARNESS_DOCKER_HOST`, and compare the key with the one on
   the machine (`/etc/ssh/ssh_host_ed25519_key.pub`). This file is built into the image.
3. **Copy the examples** to `config/deploy.yml` and `.kamal/secrets`, and fill them in.
4. **Deploy:** `bin/kamal setup` the first time, `bin/kamal deploy` after that.
5. **Make an account.** No page opens without one:
   `bin/kamal app exec "bin/rails harness:user EMAIL=you@example.com"`.
6. **Enrol a project,** in the job role, which holds the credentials that checks need:
   `bin/kamal app exec --roles job "bin/rails harness:enrol REPO=acme/shop"`.

## Before anyone else can reach it

- Put HTTPS in front. Without it, passwords and session cookies cross the network in the clear.
- The web process can write to the whole database. If it were taken over it could queue the job
  with other settings, raise a budget or release the kill switch, though it still couldn't read
  a credential or reach a worker. If that matters where you run it, keep it on a private network.

## When things run

The gem job runs once a day, at the time in `config/recurring.yml`, and whenever someone presses
"Run the gem job". Only a production deployment opens pull requests by itself
(`scheduled_job_pushes` in `config/harness.yml`). A deploy restarts the job role: a run in
progress is lost, and the next job clears it away and puts its work back.
