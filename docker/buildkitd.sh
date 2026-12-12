#!/bin/bash
# Rootless BuildKit, run by the supervisor as the `buildkit` user.
# --oci-worker-no-process-sandbox: build steps share buildkitd's PID
# namespace, so no /proc mount is needed (Akash containers can't mount).
# Cache is garbage-collected down to BUILDKIT_KEEP_MB (default 20 GB).
set -euo pipefail
addr="$1"
export XDG_RUNTIME_DIR=/home/buildkit/.run
exec rootlesskit --net=host --copy-up=/etc --disable-host-loopback \
  --state-dir="$XDG_RUNTIME_DIR/rootlesskit" \
  buildkitd --rootless --addr "$addr" \
  --root /home/buildkit/.local/share/buildkit \
  --oci-worker-no-process-sandbox \
  --oci-worker-gc --oci-worker-gc-keepstorage "${BUILDKIT_KEEP_MB:-20000}"
