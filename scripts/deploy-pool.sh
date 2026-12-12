#!/usr/bin/env bash
# Deploys a runner pool to Akash through the Console API (managed wallet).
#
#   scripts/deploy-pool.sh <pool> [--provider akash1...] [--dry-run]
#
# Pools (see pool_settings below):
#   ci     PR checks and tests. No BuildKit.
#   build  Image builds, promote, deploy. Rootless BuildKit with a warm cache.
#   probe  No GitHub registration: reports what the provider allows
#          (seccomp, no_new_privs, user namespaces) and tries a BuildKit build
#          and a Postgres start, then idles. Read it with scripts/lease-logs.ts.
#
# Env:
#   AKASH_API_KEY or AKASH_API_KEY_FILE       Console API key
#   GITHUB_RUNNER_TOKEN or GITHUB_RUNNER_TOKEN_FILE  (not needed for probe)
#   GITHUB_ORG          default OneCay
#   IMAGE               default ghcr.io/baktun14/akash-actions-runner:sha-<last image commit>
#   COUNT, CPU, MEMORY, STORAGE  override the pool's sizing
#
# Picks the cheapest open bid from an audited provider (any provider if none
# is audited) unless --provider names one. Prints the dseq; close it with
#   curl -X DELETE https://console-api.akash.network/v1/deployments/<dseq> -H "x-api-key: $AKASH_API_KEY"
set -euo pipefail

API=https://console-api.akash.network
pool="${1:?usage: deploy-pool.sh <ci|build|probe> [--provider akash1...] [--dry-run]}"
shift
provider=""
dry_run=false
while [ $# -gt 0 ]; do
  case "$1" in
    --provider) provider="$2"; shift 2 ;;
    --dry-run) dry_run=true; shift ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done

read_secret() { # NAME → value from $NAME or the file in $NAME_FILE
  local name="$1" file_var="${1}_FILE"
  if [ -n "${!name:-}" ]; then printf '%s' "${!name}"
  elif [ -n "${!file_var:-}" ]; then tr -d '\r\n' <"${!file_var}"
  fi
}

AKASH_API_KEY="$(read_secret AKASH_API_KEY)"
[ -n "$AKASH_API_KEY" ] || { echo "AKASH_API_KEY or AKASH_API_KEY_FILE is required" >&2; exit 1; }

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
# The image workflow only runs when docker/ or itself changes, so tag by the
# last commit that touched either.
image_sha="$(git -C "$repo_root" log -1 --format=%H -- docker .github/workflows/build-runner-image.yaml)"
IMAGE="${IMAGE:-ghcr.io/baktun14/akash-actions-runner:sha-$image_sha}"
GITHUB_ORG="${GITHUB_ORG:-OneCay}"

# pool → count cpu memory storage labels buildkit mode
case "$pool" in
  ci)    defaults=(2 4 8Gi 40Gi akash-ci false runner) ;;
  build) defaults=(2 4 12Gi 100Gi akash-build true runner) ;;
  probe) defaults=(1 2 4Gi 20Gi akash-probe true probe) ;;
  *) echo "unknown pool: $pool" >&2; exit 2 ;;
esac
COUNT="${COUNT:-${defaults[0]}}"
CPU="${CPU:-${defaults[1]}}"
MEMORY="${MEMORY:-${defaults[2]}}"
STORAGE="${STORAGE:-${defaults[3]}}"
LABELS="${defaults[4]}"
BUILDKIT="${defaults[5]}"
MODE="${defaults[6]}"

token_env=""
if [ "$MODE" = runner ]; then
  token="$(read_secret GITHUB_RUNNER_TOKEN)"
  [ -n "$token" ] || { echo "GITHUB_RUNNER_TOKEN or GITHUB_RUNNER_TOKEN_FILE is required" >&2; exit 1; }
  # Console stores env values encrypted (no sealedSecrets sent), so the token
  # never comes back from a GET; only the provider's container sees it.
  token_env="      - GITHUB_RUNNER_TOKEN=$token"
fi

sdl="$(cat <<SDL
version: "2.0"
services:
  runner:
    image: $IMAGE
    env:
      - MODE=$MODE
      - GITHUB_ORG=$GITHUB_ORG
      - RUNNER_LABELS=$LABELS
      - RUNNER_NAME_PREFIX=akash-$pool
      - ENABLE_BUILDKIT=$BUILDKIT
$token_env
    expose:
      - port: 8080
        as: 80
        to:
          - global: true
profiles:
  compute:
    runner:
      resources:
        cpu:
          units: $CPU
          attributes:
            arch: amd64
        memory:
          size: $MEMORY
        storage:
          - size: $STORAGE
  placement:
    dcloud:
      pricing:
        runner:
          denom: uact
          amount: 100000
deployment:
  runner:
    dcloud:
      profile: runner
      count: $COUNT
SDL
)"

echo "pool $pool: ${COUNT}x ${CPU} CPU / $MEMORY / $STORAGE, labels $LABELS, buildkit $BUILDKIT"
echo "image $IMAGE"
if $dry_run; then
  # shellcheck disable=SC2001
  sed 's/GITHUB_RUNNER_TOKEN=.*/GITHUB_RUNNER_TOKEN=<redacted>/' <<<"$sdl"
  exit 0
fi

api() { # METHOD PATH [JSON]
  curl -sS -X "$1" "$API$2" -H "x-api-key: $AKASH_API_KEY" \
    ${3:+-H "Content-Type: application/json" --data "$3"}
}

created="$(api POST /v1/deployments "$(jq -nc --arg sdl "$sdl" --arg name "onecay-runners-$pool" '{data: {sdl: $sdl, name: $name}}')")"
dseq="$(jq -r '.data.dseq // empty' <<<"$created")"
[ -n "$dseq" ] || { echo "create failed: $(jq -c 'del(.data.manifest)' <<<"$created")" >&2; exit 1; }
echo "dseq $dseq; waiting for bids"

bids="[]"
for _ in $(seq 1 20); do
  sleep 5
  bids="$(api GET "/v1/bids?dseq=$dseq" | jq -c '[.data[]? | select(.bid.state == "open") | .bid]')"
  [ "$(jq length <<<"$bids")" -ge 3 ] && break
done
[ "$(jq length <<<"$bids")" -gt 0 ] || {
  echo "no bids; closing $dseq" >&2
  api DELETE "/v1/deployments/$dseq" >/dev/null
  exit 1
}

addrs="$(jq -r '[.[].id.provider] | join(",")' <<<"$bids")"
providers="$(curl -sS "$API/v1/providers?addresses=$addrs" | jq -c '[.[] | {owner, hostUri, isAudited, region: (.ipRegion // .location // "")}]')"
table="$(jq -c --argjson p "$providers" '
  [ .[] | . as $b
    | ($p | map(select(.owner == $b.id.provider)) | first // {}) as $info
    | { provider: $b.id.provider, gseq: $b.id.gseq, oseq: $b.id.oseq,
        price: ($b.price.amount | tonumber), audited: ($info.isAudited // false),
        host: ($info.hostUri // "?") } ]
  | sort_by(.price)' <<<"$bids")"
# uact per block → USD per month (ACT ≈ $1, ~6s blocks)
jq -r '.[] | "  $\((.price * 432000 / 10000 | floor) / 100)/mo  audited=\(.audited)  \(.host)  \(.provider)"' <<<"$table"

if [ -n "$provider" ]; then
  pick="$(jq -c --arg p "$provider" 'map(select(.provider == $p)) | first // empty' <<<"$table")"
else
  pick="$(jq -c '(map(select(.audited)) | first) // first' <<<"$table")"
fi
[ -n "$pick" ] || { echo "requested provider did not bid; closing $dseq" >&2; api DELETE "/v1/deployments/$dseq" >/dev/null; exit 1; }
echo "accepting $(jq -r .host <<<"$pick")"

lease="$(api POST /v1/leases "$(jq -c --arg d "$dseq" '{leases: [{dseq: $d, gseq: .gseq, oseq: .oseq, provider: .provider}]}' <<<"$pick")")"
jq -e '.data // .deployment // .leases' <<<"$lease" >/dev/null 2>&1 || echo "lease response: $(head -c 400 <<<"$lease")" >&2

for _ in $(seq 1 60); do
  sleep 5
  status="$(api GET "/v1/deployments/$dseq" | jq -c '.data.leases[0].status.services.runner // empty | {available, total}')"
  [ -n "$status" ] && echo "  $status"
  [ -n "$status" ] && [ "$(jq '.available == .total' <<<"$status")" = true ] && break
done
echo "dseq=$dseq provider=$(jq -r .provider <<<"$pick")"
