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

These steps were done on Ubuntu 24.04 with sudo. Each says what it is for, so they can be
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

    sudo apt-get install -y uidmap slirp4netns systemd-container dbus-user-session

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
    systemctl --user enable --now docker
    docker context use rootless
    docker info | grep -i rootless                      # must print a line

If the machine already runs a system Docker daemon, the install script may stop and say what
to pass to go ahead beside it. That is expected: the two daemons don't share anything.

**6. Let the harness in, as that user and no other.** Make a key pair for the harness alone,
not a person's key, and put its public half in `/home/harness/.ssh/authorized_keys` (mode 600,
owned by `harness`, in a `.ssh` directory of mode 700).

## From where the harness runs

**7. Point the harness at the daemon.**

    export HARNESS_DOCKER_HOST=ssh://harness@worker-machine

In development this goes in `.envrc`. Deployed, the job role gets it along with the private
key, and with the machine's host key in its known hosts so it can't be sent to another machine.
The role that serves the pages gets neither.

**8. Create the closed network and its proxy.**

    worker/network-up

This makes `harness-net`, an internal network, and starts `harness-proxy`, the only container
attached to both it and the outside. The hosts a worker may reach are listed in
`worker/proxy/squid.conf`: the Anthropic API and rubygems.org. Add a host only when a project
can't be worked on without it, and run `worker/network-up` again after editing the file.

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
      ok    rubygems.org through the proxy
      ok    api.anthropic.com through the proxy
      ok    a host that isn't listed is refused by the proxy
      ok    the machine itself (192.0.2.10) is not reachable directly
      ok    the machine itself (192.0.2.10) is refused by the proxy

Run it again whenever the machine, the proxy's list or Docker changes. To see what workers
have asked for, allowed or refused:

    DOCKER_HOST=$HARNESS_DOCKER_HOST docker exec harness-proxy cat /var/log/squid/access.log

**10. Build a worker image for each project,** at the Ruby version the project runs on:

    worker/build-image shop 3.4.7

Then enrol the project (`bin/rails harness:enrol REPO=acme/shop`), which checks the image is there.

## Removing it

There are two levels, in the order they were put on.

**What the harness created on the daemon.** No sudo. Stop the harness first
(`bin/rails harness:stop`), since a run in progress loses its containers and fails.

    worker/remove          # shows what would go, and removes nothing
    worker/remove --yes    # removes it

It removes the containers and images named `harness-*` and the network `harness-net`, and
then lists anything else still on that daemon (base images it pulled, leftover volumes) with
the command that clears them. Everything it removes can be put back with `worker/network-up`
and `worker/build-image`.

**The daemon and the user.** On the worker machine, with sudo. This is the reverse of steps 1
to 6, and it deletes everything in the user's home, including every image.

    sudo machinectl shell harness@                       # as the user:
    systemctl --user disable --now docker
    dockerd-rootless-setuptool.sh uninstall
    rootlesskit rm -rf ~/.local/share/docker             # files owned by the mapped ids need this
    exit

    sudo loginctl disable-linger harness
    sudo loginctl terminate-user harness                 # ends any session still open
    sudo deluser --remove-home harness
    sudo rm /etc/apparmor.d/home.harness.bin.rootlesskit # if you created it in step 3
    sudo systemctl restart apparmor.service

Check nothing is left: `id harness` should say there is no such user, and
`grep harness /etc/subuid /etc/subgid` should print nothing (remove the lines if it does).
The packages from step 2 are ordinary system packages; leave or remove them as you like.

**On the harness's side.** Remove `HARNESS_DOCKER_HOST`, delete the key pair made in step 6,
and remove the machine's line from the job role's known hosts.

## What this does not do

- **No CPU or memory limits.** Rootless Docker needs cgroup delegation for them, which isn't on
  by default, and the scripts set none. A worker can use the whole machine until its time limit
  ends it. Don't share the machine with anything that can't tolerate that.
- **No disk quota.** Old images and build layers accumulate under `/home/harness`.
- **The proxy limits where a worker can connect, not what it sends.** A worker can send
  anything it holds to an allowed host. It holds a copy of the repository and, for a repair,
  the worker API key, which is why that key is the harness's own with its own spending limit.
- **Rootless is slower.** Networking is in user space.
