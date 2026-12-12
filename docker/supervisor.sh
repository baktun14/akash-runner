#!/bin/bash
# Runner supervisor (PID 1, root). Loops forever: mint a just-in-time runner
# config, run exactly one job as the unprivileged `runner` user, wipe what the
# job left behind, repeat. One registration per job means a job never sees
# the previous job's workspace, home or processes.
#
# The GitHub token lives only in a root-only file. Jobs run as `runner` with a
# scrubbed environment and no sudo, so they can't read it (or /proc/1/environ).
#
# Env:
#   GITHUB_RUNNER_TOKEN  fine-grained token. Org scope: "Self-hosted runners:
#                        read and write". Repo scope: "Administration: read
#                        and write".
#   GITHUB_ORG           register org-level runners (e.g. OneCay), or
#   GITHUB_REPOSITORY    register repo-level runners (owner/repo)
#   RUNNER_LABELS        comma-separated, e.g. akash-ci (self-hosted,linux,<arch>
#                        are always added)
#   RUNNER_NAME_PREFIX   default akash
#   RUNNER_GROUP_ID      org runner group id, default 1 (Default)
#   ENABLE_BUILDKIT      true → start rootless buildkitd, export BUILDKIT_HOST
#   MODE                 probe → run probe.sh, then idle (for debugging a provider)
set -uo pipefail

log() { echo "[supervisor $(date -u +%FT%TZ)] $*"; }

# Status page on :8080 (Akash needs one global port per deployment). Served
# by `nobody` from a root-written directory; holds no secrets.
STATUS_DIR=/srv/status
JOBS_DONE=0
status() { # state [runner-name]
  jq -nc --arg s "$1" --arg r "${2:-}" --arg h "$(hostname)" --argjson j "$JOBS_DONE" \
    --arg t "$(date -u +%FT%TZ)" '{state: $s, runner: $r, host: $h, jobs_done: $j, since: $t}' \
    >"$STATUS_DIR/.tmp" && mv "$STATUS_DIR/.tmp" "$STATUS_DIR/index.html"
}
install -d -m 755 "$STATUS_DIR"
status starting
(cd / && exec runuser -u nobody -- python3 -m http.server 8080 --directory "$STATUS_DIR" >/dev/null 2>&1) &

if [ "${MODE:-runner}" = "probe" ]; then
  status probing
  /usr/local/bin/probe.sh || true
  status probed
  log "probe finished; idling"
  exec sleep infinity
fi

: "${GITHUB_RUNNER_TOKEN:?GITHUB_RUNNER_TOKEN is required}"
if [ -n "${GITHUB_ORG:-}" ]; then
  API="https://api.github.com/orgs/${GITHUB_ORG}/actions/runners"
elif [ -n "${GITHUB_REPOSITORY:-}" ]; then
  API="https://api.github.com/repos/${GITHUB_REPOSITORY}/actions/runners"
else
  echo "GITHUB_ORG or GITHUB_REPOSITORY is required" >&2
  exit 1
fi

PREFIX="${RUNNER_NAME_PREFIX:-akash}"
GROUP_ID="${RUNNER_GROUP_ID:-1}"
case "$(uname -m)" in x86_64) ARCH_LABEL=x64 ;; aarch64) ARCH_LABEL=arm64 ;; *) ARCH_LABEL="$(uname -m)" ;; esac
LABELS_JSON="$(printf '%s' "self-hosted,linux,${ARCH_LABEL},${RUNNER_LABELS:-akash}" | jq -Rc 'split(",") | map(select(length > 0)) | unique')"

# Token → root-only header file. curl reads it with -H @file, so the token
# never appears in a process's argv (world-readable in /proc).
SECRETS=/run/supervisor
install -d -m 700 "$SECRETS"
printf 'Authorization: Bearer %s\n' "$GITHUB_RUNNER_TOKEN" >"$SECRETS/auth-header"
chmod 600 "$SECRETS/auth-header"
unset GITHUB_RUNNER_TOKEN

# gh_api METHOD PATH-OR-URL [JSON] → status in $GH_STATUS, body in $GH_BODY.
# Not meant for $(...): the variables must land in this shell.
GH_BODY=""
GH_STATUS=""
gh_api() {
  local method="$1" url="$2" body="${3:-}" out
  [[ "$url" == https://* ]] || url="$API$url"
  if out="$(curl -sS -w '\n%{http_code}' -X "$method" "$url" \
    -H @"$SECRETS/auth-header" -H "Accept: application/vnd.github+json" \
    -H "X-GitHub-Api-Version: 2022-11-28" ${body:+-H "Content-Type: application/json" --data "$body"})"; then
    GH_STATUS="${out##*$'\n'}"
    GH_BODY="${out%$'\n'*}"
  else
    GH_STATUS=000
    GH_BODY=""
  fi
}

# Offline runners of ours are leftovers from containers that died mid-wait.
remove_stale_runners() {
  local page=1 body ids id
  while :; do
    gh_api GET "?per_page=100&page=$page"
    [ "$GH_STATUS" = 200 ] || { log "listing runners failed: HTTP $GH_STATUS"; return 0; }
    body="$GH_BODY"
    ids="$(jq -r --arg p "$PREFIX-" '.runners[] | select(.status == "offline" and (.name | startswith($p))) | .id' <<<"$body")"
    for id in $ids; do
      gh_api DELETE "/$id"
      log "removed stale runner $id (HTTP $GH_STATUS)"
    done
    [ "$(jq '.runners | length' <<<"$body")" -lt 100 ] && return 0
    page=$((page + 1))
  done
}

BUILDKIT_ADDR="tcp://127.0.0.1:1234"
start_buildkit() {
  install -d -o buildkit -g buildkit /home/buildkit/.run
  (
    while :; do
      runuser -u buildkit -- /usr/local/bin/buildkitd.sh "$BUILDKIT_ADDR"
      log "buildkitd exited ($?); restarting in 5s"
      sleep 5
    done
  ) &
  for _ in $(seq 1 60); do
    if buildctl --addr "$BUILDKIT_ADDR" debug workers >/dev/null 2>&1; then
      log "buildkitd ready at $BUILDKIT_ADDR"
      return 0
    fi
    sleep 1
  done
  log "WARNING: buildkitd not ready after 60s; image builds will fail (see buildkitd log above)"
}

reset_job_user() {
  # Repeat until nothing of the last job's is left (a fork can race one kill).
  for _ in $(seq 1 10); do
    pgrep -u runner >/dev/null || break
    pkill -KILL -u runner 2>/dev/null || true
    sleep 0.5
  done
  find /tmp /var/tmp /dev/shm -mindepth 1 -user runner -delete 2>/dev/null || true
  rm -rf /home/runner
  install -d -o runner -g runner -m 755 /home/runner
  cp -a /etc/skel/. /home/runner/
  cp -a /opt/actions-runner /home/runner/actions-runner
  chown -R runner:runner /home/runner
}

CHILD=""
RUNNER_ID=""
shutdown() {
  log "shutting down"
  [ -n "$CHILD" ] && kill -TERM "$CHILD" 2>/dev/null && wait "$CHILD" 2>/dev/null
  if [ -n "$RUNNER_ID" ]; then
    gh_api DELETE "/$RUNNER_ID"
    log "deregistered runner $RUNNER_ID (HTTP $GH_STATUS)"
  fi
  exit 0
}
trap shutdown TERM INT

JOB_PATH=/usr/lib/postgresql/16/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
JOB_ENV=(HOME=/home/runner USER=runner LOGNAME=runner SHELL=/bin/bash LANG=C.UTF-8
  PATH="$JOB_PATH" ImageOS=ubuntu24 AKASH_RUNNER=1)

if [ "${ENABLE_BUILDKIT:-false}" = "true" ]; then
  start_buildkit
  JOB_ENV+=(BUILDKIT_HOST="$BUILDKIT_ADDR")
fi

remove_stale_runners
log "labels: $LABELS_JSON → $API"

while :; do
  reset_job_user
  name="$PREFIX-$(hostname | tail -c 17)-$(date +%s)"
  body="$(jq -nc --arg n "$name" --argjson g "$GROUP_ID" --argjson l "$LABELS_JSON" \
    '{name: $n, runner_group_id: $g, labels: $l, work_folder: "_work"}')"
  gh_api POST /generate-jitconfig "$body"
  resp="$GH_BODY"
  if [ "$GH_STATUS" != 201 ]; then
    status registration-failed
    log "generate-jitconfig failed: HTTP $GH_STATUS $(jq -r '.message? // empty' <<<"$resp" 2>/dev/null); retrying in 60s"
    sleep 60 &
    wait $!
    continue
  fi
  RUNNER_ID="$(jq -r '.runner.id' <<<"$resp")"
  jit="$(jq -r '.encoded_jit_config' <<<"$resp")"
  log "registered $name (id $RUNNER_ID); waiting for a job"
  status listening "$name"

  # The runner reads --jitconfig from ACTIONS_RUNNER_INPUT_JITCONFIG. Handed
  # over on stdin: never argv (world-readable in /proc), never a path in a
  # directory the job user controls.
  # shellcheck disable=SC2016 # expanded by the job user's shell
  runuser -u runner -- env -i "${JOB_ENV[@]}" bash -c '
    IFS= read -r ACTIONS_RUNNER_INPUT_JITCONFIG
    export ACTIONS_RUNNER_INPUT_JITCONFIG
    exec ~/actions-runner/run.sh </dev/null' <<<"$jit" &
  CHILD=$!
  wait "$CHILD"
  exit_code=$?
  CHILD=""
  RUNNER_ID=""
  JOBS_DONE=$((JOBS_DONE + 1))
  log "runner $name exited ($exit_code)"
  status resetting
done
