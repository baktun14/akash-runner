#!/bin/bash
# Reports what this provider's containers allow, then tries the two things
# the runner needs: a rootless BuildKit build with RUN + chown, and a
# Postgres cluster with PostGIS + pgvector. Run with MODE=probe.
set -uo pipefail
say() { echo "[probe] $*"; }

say "kernel: $(uname -r) arch: $(uname -m) cpus: $(nproc) mem: $(free -h | awk '/Mem/ {print $2}')"
say "disk: $(df -h / | awk 'NR==2 {print $2 " total, " $4 " free"}')"
grep -E '^(Seccomp|NoNewPrivs|CapEff|CapBnd):' /proc/self/status | sed 's/^/[probe] /'
say "apparmor: $(cat /proc/self/attr/current 2>/dev/null || echo n/a)"
say "max_user_namespaces: $(cat /proc/sys/user/max_user_namespaces 2>/dev/null || echo n/a)"
say "apparmor_restrict_unprivileged_userns: $(cat /proc/sys/kernel/apparmor_restrict_unprivileged_userns 2>/dev/null || echo n/a)"
if runuser -u buildkit -- unshare -U -r true 2>/tmp/unshare.err; then say "unshare -U (as buildkit): ok"; else say "unshare -U (as buildkit): FAIL $(cat /tmp/unshare.err)"; fi

say "--- buildkit"
install -d -o buildkit -g buildkit /home/buildkit/.run
runuser -u buildkit -- /usr/local/bin/buildkitd.sh tcp://127.0.0.1:1234 >/tmp/buildkitd.log 2>&1 &
ok=""
for _ in $(seq 1 60); do
  buildctl --addr tcp://127.0.0.1:1234 debug workers >/dev/null 2>&1 && { ok=1; break; }
  sleep 1
done
if [ -n "$ok" ]; then
  ctx="$(mktemp -d)"
  printf 'FROM alpine:3.22\nRUN apk add --no-cache libstdc++ && adduser -D -u 1001 app && echo hi >/hello && chown app /hello\n' >"$ctx/Dockerfile"
  if buildctl --addr tcp://127.0.0.1:1234 build --frontend dockerfile.v0 --local context="$ctx" --local dockerfile="$ctx" >/tmp/build.log 2>&1; then
    say "buildkit build: OK"
  else
    say "buildkit build: FAIL"; tail -20 /tmp/build.log | sed 's/^/[probe]   /'
  fi
else
  say "buildkitd: FAILED TO START"; tail -20 /tmp/buildkitd.log | sed 's/^/[probe]   /'
fi

say "--- postgres"
pgdir="$(runuser -u runner -- mktemp -d)"
if runuser -u runner -- bash -c "
  set -e
  export PATH=/usr/lib/postgresql/16/bin:\$PATH
  initdb -D '$pgdir/data' -U postgres --auth=trust -E UTF8 >/dev/null
  pg_ctl -D '$pgdir/data' -l '$pgdir/log' -w -o \"-p 5434 -k $pgdir -c listen_addresses=127.0.0.1\" start >/dev/null
  psql -h 127.0.0.1 -p 5434 -U postgres -qAtc 'CREATE EXTENSION postgis; CREATE EXTENSION vector; CREATE EXTENSION pg_trgm; SELECT postgis_lib_version(), extversion FROM pg_extension WHERE extname = '\''vector'\'''
  pg_ctl -D '$pgdir/data' -m fast stop >/dev/null
" 2>/tmp/pg.err; then say "postgres: OK"; else say "postgres: FAIL"; sed 's/^/[probe]   /' /tmp/pg.err; fi
