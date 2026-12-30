# Shared steps for anything that runs in a worker container: an agent run (worker/run) or
# an attempt with no model (playbooks/gems/attempt). Sourced, not executed. All of this is the trusted
# side: it runs where the harness does, and the container, on the worker machine, only ever receives copies.

# The Docker daemon that runs worker containers. Never the one this code itself runs under.
: "${HARNESS_DOCKER_HOST:?set HARNESS_DOCKER_HOST: the Docker daemon that runs worker containers, such as ssh://harness@worker-machine}"
export DOCKER_HOST="$HARNESS_DOCKER_HOST"
# A connection that goes quiet fails after a minute, where git would otherwise wait for ever.
export GIT_HTTP_LOW_SPEED_LIMIT="${GIT_HTTP_LOW_SPEED_LIMIT:-1000}" GIT_HTTP_LOW_SPEED_TIME="${GIT_HTTP_LOW_SPEED_TIME:-60}"
: "${HARNESS_REPO:?set HARNESS_REPO=owner/name: which repo to work on}"
harness_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# harness_begin <prefix>: name the run and make its record directory. The control plane names the
# run itself (HARNESS_RUN_ID), so it knows the name before anything starts and can clean up after
# a run that never reported back. Run by hand, a script names its own.
harness_begin() {
  run_id="${HARNESS_RUN_ID:-$1$(date +%Y%m%d-%H%M%S)}"
  [[ "$run_id" =~ ^[ar][0-9]{8}-[0-9]{6}$ ]] || { echo "not a run id: $run_id" >&2; exit 2; }
  started="$(date +%s)"
  out="${HARNESS_DATA:-$harness_root}/runs/$run_id"
  mkdir -p "$out"
  container="harness-$run_id"
  database="harness-pg-$run_id"
  clone="$(mktemp -d)"
  # However this ends, killed at its time limit included: no containers and no clone left behind.
  trap 'rm -rf "$clone"; docker rm -f -v "$container" "$database" >/dev/null 2>&1 || true' EXIT
}

# harness_container [with-api-key]: a fresh clone, made here with the bot's read-only token so the
# worker never sees a GitHub credential, copied into a container that exists for this run only. The container joins
# harness-net, an internal network whose one way out is a proxy with a short list of hosts. It is
# given the model API key only when asked, and by name, so the value never appears in a command.
harness_container() {
  "$harness_root/gate/clone" "$clone/repo" --depth 1
  git -C "$clone/repo" rev-parse HEAD > "$out/base-commit"
  # The project's own settings (.harness.yml), read here from main as it was cloned, before any
  # container exists. A malformed file stops the run.
  "$harness_root/worker/project-config" "$clone/repo" "${HARNESS_REPO#*/}" > "$out/project.json"
  # For testing the harness only: HARNESS_PLANT names a directory of files to lay over the clone
  # before the run, to create a situation the real repo doesn't have (an upgrade that breaks).
  # The run is marked, and gate/propose refuses to turn a planted run into a pull request.
  if [ -n "${HARNESS_PLANT:-}" ]; then
    cp -r "$HARNESS_PLANT/." "$clone/repo/"
    git -C "$clone/repo" add -A
    git -C "$clone/repo" -c user.name=harness -c user.email=harness@localhost commit --quiet -m "Planted for a harness test"
    echo "$HARNESS_PLANT" > "$out/planted"
  fi
  # The two doors of the proxy (worker/proxy/squid.conf): a tunnel to the model's API, and the
  # gem registry to read from. Bundler is told to use the second in place of rubygems.org.
  local proxy=http://harness-proxy:3128 registry=http://harness-proxy:3129 key=()
  [ "${1:-}" = with-api-key ] && key=(-e ANTHROPIC_API_KEY)
  ANTHROPIC_API_KEY="${HARNESS_WORKER_API_KEY:-}" \
    docker run -d --name "$container" --network harness-net "${key[@]}" \
      -e HTTPS_PROXY="$proxy" -e HTTP_PROXY="$proxy" -e https_proxy="$proxy" -e http_proxy="$proxy" \
      -e NO_PROXY=localhost,127.0.0.1,harness-proxy -e no_proxy=localhost,127.0.0.1,harness-proxy \
      -e "BUNDLE_MIRROR__HTTPS://RUBYGEMS__ORG/=$registry" -e HARNESS_REGISTRY="$registry" \
      -e PGHOST="$database" -e PGUSER=postgres -e PGPASSWORD=postgres \
      "${HARNESS_IMAGE:-harness-worker:${HARNESS_REPO#*/}}" sleep infinity >/dev/null
  docker cp "$clone/repo/." "$container:/home/worker/repo"
  docker exec -u root "$container" chown -R worker:worker /home/worker/repo
  # Hand over the harness's copy of the gem index, so bundler fetches only what is new.
  "$harness_root/playbooks/gems/gem-index" "$container" || true
}

# in_repo <command>: run a command in the repo inside the container, with a wall-clock limit
# enforced from here.
in_repo() {
  timeout "${STEP_TIMEOUT:-900}" docker exec "$container" bash -lc "cd /home/worker/repo && $1" </dev/null
}

# harness_setup: what a task that runs the checks needs. A throwaway database on the same closed
# network (its password is not a secret: it holds nothing and only this run can reach it), the
# app's gems, and the advisory database, which lives on GitHub where workers can't go, so it is
# fetched here and handed over.
harness_setup() {
  docker run -d --name "$database" --network harness-net -e POSTGRES_PASSWORD=postgres postgres:18.7 >/dev/null
  until docker exec "$container" pg_isready -q; do sleep 1; done
  in_repo "$(ruby -rjson -e 'print JSON.parse(File.read(ARGV[0]))["setup"]' "$out/project.json")" > "$out/setup.txt" 2>&1
  git clone --quiet --depth 1 https://github.com/rubysec/ruby-advisory-db.git "$clone/advisories"
  docker exec "$container" mkdir -p /home/worker/.local/share
  docker cp "$clone/advisories" "$container:/home/worker/.local/share/ruby-advisory-db"
  docker exec -u root "$container" chown -R worker:worker /home/worker/.local/share
}

# harness_gates <label>: run the project's checks, as its .harness.yml on main names them,
# started by this script and not by whatever is being checked, and record each one's output and
# whether it passed. Returns non-zero if any failed. (CI also audits JavaScript pins, which needs
# a registry workers can't reach.)
harness_gates() {
  local dir="$out/gates-$1" name command failed=0
  mkdir -p "$dir"
  while IFS='|' read -r name command; do
    if in_repo "$command" > "$dir/$name.txt" 2>&1; then echo pass; else echo fail; failed=1; fi > "$dir/$name.result"
  done < <(ruby -rjson -e 'JSON.parse(File.read(ARGV[0]))["checks"].each { |c| puts "#{c["name"]}|#{c["command"]}" }' "$out/project.json")
  return "$failed"
}

# harness_collect: whatever changed, as a diff. Everything is staged first so that new files are
# in it too.
harness_collect() {
  docker exec "$container" git -C /home/worker/repo add -A
  docker exec "$container" git -C /home/worker/repo status --short > "$out/status.txt"
  docker exec "$container" git -C /home/worker/repo diff --cached > "$out/changes.diff"
  # That diff is the worker's text. What it really changes is read here, by this side's git on
  # the clean clone this side made: the files, and the lockfile as it ends up. The guards read
  # that. If this fails there is nothing for them to read, and they refuse.
  rm -f "$out/change.json"
  "$harness_root/gate/read-change" "$clone/repo" "$out" > "$out/change.txt" 2>&1 || true
}

# harness_network_log: everything this run tried to reach, allowed or denied, from the proxy's log.
harness_network_log() {
  docker exec harness-proxy cat /var/log/squid/access.log 2>/dev/null |
    awk -v from="$started" '$1 >= from {print $4, $6, $7}' > "$out/network.txt" || true
}
