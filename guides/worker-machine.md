# Preparing a worker machine

Workers are containers that run a project's own code, and for a repair, an AI agent with a
shell. The harness treats both as untrusted. The worker machine is where they run, and this
guide sets it up so that what a worker can do is decided by the machine and not by good
behaviour:

- Containers run under a Docker daemon that belongs to an unprivileged user. Root inside a
  container is that user outside it, so a worker that escapes its container has no sudo and
  no access to anything else on the machine.
- Containers sit on a network with no route out. The one exception is a proxy that allows a
  short list of hosts and logs every request.
- The harness controls that daemon over SSH and holds nothing else on the machine.

The worker machine can be the machine the harness itself runs on, or another one. Either way
the harness's own containers and the workers use different Docker daemons.

These steps were followed on a fresh Ubuntu 24.04 server with sudo. Each says what it is for, so they can be
adapted to another distribution. Steps 1 to 6 are run on the worker machine by someone with
sudo; from step 7 on, everything is run from where the harness is.

## On the worker machine

**1. Create the user.** No sudo, and not in the `docker` group, which would let it use the
machine's main daemon.

    sudo adduser --disabled-password --gecos "" harness
    grep ^harness: /etc/subuid /etc/subgid     # adduser gives it a range in each; both must print a line

The ranges are what let it run containers: ids inside a container map to ids in that range,
which no real user has.

**2. Install what rootless Docker needs.**

    sudo apt-get update
    sudo apt-get install -y uidmap slirp4netns systemd-container dbus-user-session
    echo nf_tables | sudo tee /etc/modules-load.d/harness.conf   # load this now and at every boot:
    sudo modprobe nf_tables                                      # Docker's networking needs it

**3. Allow the user to create user namespaces.** Ubuntu 24.04 blocks them for unprivileged
programs unless an AppArmor profile names the program. Skip this on a system that doesn't
(`sysctl kernel.apparmor_restrict_unprivileged_userns` prints 0, or the setting doesn't
exist). Create `/etc/apparmor.d/home.harness.bin.rootlesskit`:

    abi <abi/4.0>,
    include <tunables/global>
    "/home/harness/bin/rootlesskit" flags=(unconfined) {
      userns,
      include if exists <local/home.harness.bin.rootlesskit>
    }

then `sudo systemctl restart apparmor.service`.

**4. Let the user's services run with nobody logged in.** Without this the daemon stops when
the last session ends.

    sudo loginctl enable-linger harness

**5. Install the rootless daemon, as the user.** It needs a real login session, which `sudo su`
doesn't give:

    sudo machinectl shell harness@
    curl -fsSL https://get.docker.com/rootless | sh     # binaries go in ~/bin; the system Docker is untouched
    sed -i '1i export PATH="$HOME/bin:$PATH"' ~/.bashrc    # must be the first line: see below
    exit

The installer starts the daemon and sets it to start at boot. The line in `.bashrc` is what lets
the harness find `docker`: it connects over SSH, and an SSH command reads only the top of that
file. Without it everything after this fails, unless the machine happens to have another Docker.

This works beside a system Docker daemon: the two don't share anything. If the installer stops
because of one, it says what to pass to go ahead.

**6. Let the harness in, as that user and no other.** Where the harness runs, make a key pair
for it alone, not a person's key:

    ssh-keygen -t ed25519 -N "" -C harness -f ~/.ssh/harness

Copy `~/.ssh/harness.pub` to the worker machine, and there:

    sudo install -d -m 700 -o harness -g harness /home/harness/.ssh
    sudo install -m 600 -o harness -g harness harness.pub /home/harness/.ssh/authorized_keys

## From where the harness runs

You need the `docker` command here too, with its buildx plugin, but no daemon.

**7. Point the harness at the daemon.** Tell SSH which key to use, in `~/.ssh/config`:

    Host worker-machine
      User harness
      IdentityFile ~/.ssh/harness

then connect once by hand, to check the machine's key and accept it:

    ssh harness@worker-machine docker info | grep -i rootless    # must print a line
    export HARNESS_DOCKER_HOST=ssh://harness@worker-machine

When the harness and the workers share one machine, `worker-machine` is `localhost`.

In development this goes in `.envrc`. Deployed, the job role gets it along with the private
key, and with the machine's host key in its known hosts so it can't be sent to another machine.
The role that serves the pages gets neither.

**8. Create the closed network and its proxy.**

    worker/network-up

This makes `harness-net`, an internal network, and starts `harness-proxy`, the one lasting
container attached to both it and the outside. What a worker may reach is in
`worker/proxy/squid.conf`:

- **The gem registry, read-only.** The worker asks the proxy in plain HTTP and the proxy asks
  rubygems.org, passing on only reads. A worker can install gems and can't publish one.
- **Nothing else.** There are no tunnels, because the proxy can't see inside one. Whatever
  else a worker asks for is refused and recorded.

A run that needs the model gets a second proxy from the same image, for that run only: the
model's door (`worker/proxy/model.conf`). It holds the API key and the worker doesn't. It
passes on only message calls, dropping whatever key a request came with and adding its own.

Open another door only when a project can't be worked on without it, as one the proxy can see
through, and run `worker/network-up` again after editing either file.

**9. Check the machine.**

    worker/check-machine

It changes nothing. It should end with "every check passed":

    the daemon (ssh://harness@worker-machine)
      ok    the daemon answers
      ok    it is rootless: a container's root is harness outside it
    the user (harness)
      ok    it has no sudo
      ok    it can't use the machine's main Docker daemon
    the network
      ok    harness-net exists and is internal: no route out
      ok    harness-proxy is running
    from a container on harness-net
      ok    nothing direct to the internet
      ok    the gem registry can be read through the proxy
      ok    nothing can be sent to the gem registry
      ok    no tunnel to rubygems.org, which the proxy couldn't see inside
      ok    no tunnel to api.anthropic.com either
      ok    the model's door passes a message call on to the API
      ok    the model's door refuses any other call
      ok    a host that isn't listed is refused by the proxy
      ok    the machine itself (192.0.2.10) is not reachable directly
      ok    the machine itself (192.0.2.10) is refused by the proxy

Run it again whenever the machine, the proxy's list or Docker changes. To see what workers
have asked for, allowed or refused:

    DOCKER_HOST=$HARNESS_DOCKER_HOST docker exec harness-proxy cat /var/log/squid/access.log

**10. Build a worker image for each project,** at the Ruby version the project runs on:

    worker/build-image shop 3.4.7

If a project's gems need a system library the image lacks (an image library, say), name the
Debian packages after the version: `worker/build-image gallery 3.4.7 libvips-dev`.

Then enrol the project (`bin/rails harness:enrol REPO=acme/shop`), which checks the image is there.

## Removing it

There are two levels, in the order they were put on.

**What the harness created on the daemon.** No sudo. Stop the harness first
(`bin/rails harness:stop`), since a run in progress loses its containers and fails.

    worker/remove          # shows what would go, and removes nothing
    worker/remove --yes    # removes it

It removes the proxy, any containers of runs, the worker images and the network `harness-net`, and
then lists anything else still on that daemon (base images it pulled, leftover volumes) with
the command that clears them. Everything it removes can be put back with `worker/network-up`
and `worker/build-image`.

**The daemon and the user.** On the worker machine, with sudo. This is the reverse of steps 1
to 6, and it deletes everything in the user's home, including every image.

    sudo machinectl shell harness@                       # as the user:
    dockerd-rootless-setuptool.sh uninstall
    rootlesskit rm -rf ~/.local/share/docker             # files owned by the mapped ids need this
    exit

    sudo loginctl disable-linger harness
    sudo loginctl terminate-user harness                 # ends any session still open
    sudo deluser --remove-home harness
    sudo apparmor_parser -R /etc/apparmor.d/home.harness.bin.rootlesskit   # if you made it in step 3:
    sudo rm /etc/apparmor.d/home.harness.bin.rootlesskit                   # unload it, then delete it
    sudo rm /etc/modules-load.d/harness.conf

Check nothing is left: `id harness` should say there is no such user, and
`grep harness /etc/subuid /etc/subgid` should print nothing (remove the lines if it does).
The packages from step 2 are ordinary system packages; leave or remove them as you like.

**On the harness's side.** Remove `HARNESS_DOCKER_HOST` and the entry in `~/.ssh/config`, delete
the key pair made in step 6,
and remove the machine's line from the job role's known hosts.

## What this does not do

- **No CPU or memory limits.** Rootless Docker needs cgroup delegation for them, which isn't on
  by default, and the scripts set none. A worker can use the whole machine until its time limit
  ends it. Don't share the machine with anything that can't tolerate that.
- **No disk quota.** Old images and build layers accumulate under `/home/harness`.
- **During a repair, a worker can spend.** It holds no key, but anything running in it can ask
  the model's door for a message, on the harness's account, until the run's time limit. That
  is why the key is the harness's own, with its own spending limit. What a worker sends that
  way reaches only that account.
- **Rootless is slower.** Networking is in user space.
