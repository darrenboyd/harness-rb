# Creating the harness's GitHub App

The harness acts on GitHub as a GitHub App that you create and own. It never uses a person's
login. This is what makes its work easy to tell apart and easy to take away: its commits and
pull requests carry the App's name, it can touch only the repositories you install it on, and
uninstalling it ends its access at once.

You need to be able to create an App on the account or organization that owns the repositories,
and to install it there.

## 1. Create the App

From a clone of this repository, with Ruby installed:

    control/create-github-app                # the App belongs to your account
    control/create-github-app --org acme     # or to an organization

It prints an address on your own machine. Open it in a browser signed in to GitHub and press
**Continue to GitHub**. GitHub shows the App's name, which you can change (pull requests will be
opened by `<name>[bot]`), and one button: **Create GitHub App**.

That's all. The permissions are already filled in, the webhook is off, and only the account that
owns the App can install it. The private key goes straight from GitHub into a file only you can
read, under `~/.config/harness`, and the command prints the two lines to put in `.envrc`.
Anyone who has that file can act as the App, so keep it out of every repository.

If the browser is on another machine, the command says how to reach it over SSH. If you can't
run the command at all, see "By hand" at the end.

## 2. Choose its repositories

The last page links to GitHub's install page. Choose **Only select repositories** and pick the
ones the harness should work on. You can change the list later under **Settings → Applications →
Installed GitHub Apps → Configure**.

## What it may do

| Permission | Level | What the harness does with it |
|---|---|---|
| Contents | Read and write | Clones the repository, pushes branches named `harness/<topic>`, and merges the default branch into one of its own branches to bring it up to date. |
| Pull requests | Read and write | Opens pull requests, reads its own, edits their descriptions, and closes one of its own when the default branch already has what it proposed. |
| Checks, Commit statuses | Read-only | Reads how your CI went on each commit it pushed, and records it beside its own result. CI services report in one of these two ways. |
| Metadata | Read-only | GitHub requires it. The harness uses it to read the repository's default branch. |

It asks for no organization or account permissions.

The App is granted more than any one step uses. Each step asks GitHub for a token limited to
one repository and to what that step needs: cloning gets read-only contents, reading pull
requests gets read-only on both, and only the step that pushes gets write. Tokens last an hour.

What it is deliberately not given:

- **Workflows.** It cannot change files under `.github/workflows`, so it cannot change the
  checks that judge its own work.
- **Administration.** It cannot change branch protection, settings or who has access.
- **Merging rights beyond a normal contributor's.** Contents write does allow a push to an
  unprotected branch. The harness's own code pushes only to `harness/<topic>` branches, but
  that is its code and not GitHub's rule. Protect your default branch (require a pull request)
  so GitHub enforces it too.
- **Secrets, Actions, issues, deployments, packages.** Not used.

## 3. Give the harness the ID and the key

Only trusted harness code reads these. They are never passed into a worker container.

In development, in `.envrc` (see `.envrc.example`):

    export HARNESS_GITHUB_APP_ID=123456
    export HARNESS_GITHUB_APP_KEY_PATH=/path/outside/the/repo/acme-harness.private-key.pem

Deployed, the key is passed as one line, since a secret given to a container must be one:

    HARNESS_GITHUB_APP_ID=123456
    HARNESS_GITHUB_APP_KEY_BASE64=$(base64 -w0 /path/to/acme-harness.private-key.pem)

Give both to the role that does the work (the job role), and not to the role that serves the
pages, which needs no credentials.

## 4. Check it

Ask for a token for one repository. This prints what the App may do and never prints the token:

    control/github_app.rb acme/shop

    app:          acme-harness (acts as acme-harness[bot])
    app may:      checks=read, contents=write, metadata=read, pull_requests=write, statuses=read
    token for:    acme/shop
    token may:    contents=write, metadata=read, pull_requests=write
    expires in:   60 minutes

Then enrol the repository, which checks the installation and its permissions again along with
everything else the harness needs:

    bin/rails harness:enrol REPO=acme/shop

If something is wrong:

| What you see | What it means |
|---|---|
| `404 Not Found` on `/repos/acme/shop/installation`, or "not installed on acme/shop" | The App isn't installed on that repository, or the name is wrong. Go back to step 2. |
| `401` with "A JSON web token could not be decoded" or "'Issuer' claim ('iss') must be an Integer" | The App ID or the key is wrong, or the key belongs to another App. |
| "it needs write on contents" (or pull_requests) | The permission is missing. Change it on the App's **Permissions & events** page, then accept the new permissions on the installation: GitHub asks the account owner to approve them before they apply. |
| `401` soon after it worked | The machine's clock is off by more than a minute or so. The key signs a short-lived request that carries the time. |

## If you made the App before it needed this

The harness asked for less at first. It keeps working without **Checks** and **Commit statuses**, and
shows CI as "not allowed". To add them: on the App's **Permissions & events** page set both to
read-only and save, then approve the change on the installation. Afterwards
`bin/rails harness:ci`, in the job role, reads the results for earlier runs too.

## Taking it away

- **One repository:** remove it from the installation (**Configure**, as in step 2), and run
  `bin/rails harness:unenrol PROJECT=shop`.
- **Everything, now:** uninstall the App, or delete its private key on the App's settings page.
  Either stops every token from being issued. Tokens already issued stop working when the App
  is uninstalled, and otherwise within the hour.
- Pull requests and branches the App made stay until you close and delete them.

## By hand

**Settings → Developer settings → GitHub Apps → New GitHub App,** under your account or the
organization's. Any homepage URL will do. Untick the webhook's **Active**, set Contents and Pull
requests to read and write, and Checks and Commit statuses to read-only, under **Repository permissions**, and choose **Only on this account**.
Then copy the **App ID** from its page, and choose **Generate a private key** to download the key.
