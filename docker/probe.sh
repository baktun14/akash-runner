#!/bin/bash
# Reports what this provider's containers allow (no_new_privs, seccomp,
# AppArmor, user namespaces) and starts a Postgres cluster with PostGIS +
# pgvector the way CI does. Run with MODE=probe.
set -uo pipefail
say() { echo "[probe] $*"; }

say "kernel: $(uname -r) arch: $(uname -m) cpus: $(nproc) mem: $(free -h | awk '/Mem/ {print $2}')"
say "disk: $(df -h / | awk 'NR==2 {print $2 " total, " $4 " free"}')"
grep -E '^(Seccomp|NoNewPrivs|CapEff|CapBnd):' /proc/self/status | sed 's/^/[probe] /'
say "apparmor: $(cat /proc/self/attr/current 2>/dev/null || echo n/a)"
say "max_user_namespaces: $(cat /proc/sys/user/max_user_namespaces 2>/dev/null || echo n/a)"
say "apparmor_restrict_unprivileged_userns: $(cat /proc/sys/kernel/apparmor_restrict_unprivileged_userns 2>/dev/null || echo n/a)"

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
