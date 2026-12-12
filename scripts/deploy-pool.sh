#!/usr/bin/env bash
# Deploys a runner pool to Akash through the Console API (managed wallet).
#
#   scripts/deploy-pool.sh <ci|build|probe> [--provider akash1...] [--dry-run]
#
# Pools:
#   ci     PR checks, tests, lint, security scans. Runners only.
#   build  Image builds, promote, deploy. Runners plus kaniko `builder`
#          services they reach at http://builder:9000 (kaniko-build).
#   probe  No GitHub registration: reports what the provider allows
#          (seccomp, no_new_privs, user namespaces) and starts Postgres, then
#          idles. Read it with scripts/lease-logs.ts.
#
# Env:
#   AKASH_API_KEY or AKASH_API_KEY_FILE               Console API key
#   GITHUB_RUNNER_TOKEN or GITHUB_RUNNER_TOKEN_FILE   (not needed for probe)
#   GITHUB_ORG             default OneCay
#   RUNNER_IMAGE, BUILDER_IMAGE
#                          default ghcr.io/baktun14/akash-actions-runner:{,builder-}sha-<last image commit>
#   COUNT, CPU, MEMORY, STORAGE                        runner sizing override
#   BUILDER_COUNT, BUILDER_CPU, BUILDER_MEMORY, BUILDER_STORAGE
#
#   PROVIDER_DOMAIN        default akash.pub: only providers whose host is under
#                          this domain may win the lease ("" allows any)
#
# Picks the cheapest open bid from an audited provider under PROVIDER_DOMAIN
# unless --provider names one. Prints the dseq; close it with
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

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
api_key="$(read_secret AKASH_API_KEY)"
[ -n "$api_key" ] || { echo "AKASH_API_KEY or AKASH_API_KEY_FILE is required" >&2; exit 1; }
printf 'x-api-key: %s\n' "$api_key" >"$work/auth"
chmod 600 "$work/auth"

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
# The image workflow only runs when its inputs change, so tag by the last
# commit that touched them.
image_sha="$(git -C "$repo_root" log -1 --format=%H -- docker builder .github/workflows/build-runner-image.yaml)"
RUNNER_IMAGE="${RUNNER_IMAGE:-ghcr.io/baktun14/akash-actions-runner:sha-$image_sha}"
BUILDER_IMAGE="${BUILDER_IMAGE:-ghcr.io/baktun14/akash-actions-runner:builder-sha-$image_sha}"
GITHUB_ORG="${GITHUB_ORG:-OneCay}"
PROVIDER_DOMAIN="${PROVIDER_DOMAIN-akash.pub}"

# pool → runner count, cpu, memory, storage, label, mode
case "$pool" in
  ci)    defaults=(2 4 8Gi 40Gi akash-ci runner) ;;
  build) defaults=(2 2 4Gi 20Gi akash-build runner) ;;
  probe) defaults=(1 2 4Gi 20Gi akash-probe probe) ;;
  *) echo "unknown pool: $pool" >&2; exit 2 ;;
esac
COUNT="${COUNT:-${defaults[0]}}"
CPU="${CPU:-${defaults[1]}}"
MEMORY="${MEMORY:-${defaults[2]}}"
STORAGE="${STORAGE:-${defaults[3]}}"
LABEL="${defaults[4]}"
MODE="${defaults[5]}"
BUILDER_COUNT="${BUILDER_COUNT:-2}"
BUILDER_CPU="${BUILDER_CPU:-4}"
BUILDER_MEMORY="${BUILDER_MEMORY:-12Gi}"
BUILDER_STORAGE="${BUILDER_STORAGE:-60Gi}"

runner_secrets=""
if [ "$MODE" = runner ]; then
  token="$(read_secret GITHUB_RUNNER_TOKEN)"
  [ -n "$token" ] || { echo "GITHUB_RUNNER_TOKEN or GITHUB_RUNNER_TOKEN_FILE is required" >&2; exit 1; }
  # Console stores env values encrypted (no sealedSecrets sent), so neither
  # token ever comes back from a GET; only the provider's containers see them.
  runner_secrets="      - GITHUB_RUNNER_TOKEN=$token"
fi

builder_service="" builder_profile="" builder_pricing="" builder_deployment=""
if [ "$pool" = build ]; then
  builder_token="$(openssl rand -hex 24)"
  runner_secrets+=$'\n'"      - KANIKO_BUILDER_URL=http://builder:9000"$'\n'"      - KANIKO_BUILDER_TOKEN=$builder_token"
  builder_service="$(cat <<YAML
  builder:
    image: $BUILDER_IMAGE
    env:
      - BUILDER_TOKEN=$builder_token
    expose:
      - port: 9000
        to:
          - service: runner
YAML
)"
  builder_profile="$(cat <<YAML
    builder:
      resources:
        cpu:
          units: $BUILDER_CPU
          attributes:
            arch: amd64
        memory:
          size: $BUILDER_MEMORY
        storage:
          - size: $BUILDER_STORAGE
YAML
)"
  builder_pricing="$(cat <<YAML
        builder:
          denom: uact
          amount: 100000
YAML
)"
  builder_deployment="$(cat <<YAML
  builder:
    dcloud:
      profile: builder
      count: $BUILDER_COUNT
YAML
)"
fi

sdl="$(cat <<SDL
version: "2.0"
services:
  runner:
    image: $RUNNER_IMAGE
    env:
      - MODE=$MODE
      - GITHUB_ORG=$GITHUB_ORG
      - RUNNER_LABELS=$LABEL
      - RUNNER_NAME_PREFIX=akash-$pool
$runner_secrets
    expose:
      - port: 8080
        as: 80
        to:
          - global: true
$builder_service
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
$builder_profile
  placement:
    dcloud:
      pricing:
        runner:
          denom: uact
          amount: 100000
$builder_pricing
deployment:
  runner:
    dcloud:
      profile: runner
      count: $COUNT
$builder_deployment
SDL
)"
# Drop the blank lines the optional blocks leave behind.
sdl="$(grep -v '^$' <<<"$sdl")"

echo "pool $pool: runners ${COUNT}x ${CPU} CPU / $MEMORY / $STORAGE, label $LABEL"
[ "$pool" = build ] && echo "  builders ${BUILDER_COUNT}x ${BUILDER_CPU} CPU / $BUILDER_MEMORY / $BUILDER_STORAGE"
echo "images $RUNNER_IMAGE"
[ "$pool" = build ] && echo "       $BUILDER_IMAGE"
if $dry_run; then
  sed -E 's/((GITHUB_RUNNER|KANIKO_BUILDER|BUILDER)_TOKEN)=.*/\1=<redacted>/' <<<"$sdl"
  exit 0
fi

api() { # METHOD PATH [JSON]
  curl -sS -X "$1" "$API$2" -H @"$work/auth" \
    ${3:+-H "Content-Type: application/json" --data "$3"}
}

created="$(api POST /v1/deployments "$(jq -nc --arg sdl "$sdl" --arg name "onecay-runners-$pool" '{data: {sdl: $sdl, name: $name}}')")"
dseq="$(jq -r '.data.dseq // empty' <<<"$created")"
[ -n "$dseq" ] || { echo "create failed: $(jq -c 'del(.data.manifest)' <<<"$created")" >&2; exit 1; }
echo "dseq $dseq; waiting for bids"

bids="[]"
# Give slower providers a minute to bid before comparing prices.
for i in $(seq 1 20); do
  sleep 5
  bids="$(api GET "/v1/bids?dseq=$dseq" | jq -c '[.data[]? | select(.bid.state == "open") | .bid]')"
  [ "$i" -ge 12 ] && [ "$(jq length <<<"$bids")" -gt 0 ] && break
done
[ "$(jq length <<<"$bids")" -gt 0 ] || {
  echo "no bids; closing $dseq" >&2
  api DELETE "/v1/deployments/$dseq" >/dev/null
  exit 1
}

addrs="$(jq -r '[.[].id.provider] | join(",")' <<<"$bids")"
providers="$(curl -sS "$API/v1/providers?addresses=$addrs" | jq -c '[.[] | {owner, hostUri, isAudited}]')"
table="$(jq -c --argjson p "$providers" '
  [ .[] | . as $b
    | ($p | map(select(.owner == $b.id.provider)) | first // {}) as $info
    | { provider: $b.id.provider, gseq: $b.id.gseq, oseq: $b.id.oseq,
        price: ($b.price.amount | tonumber), audited: ($info.isAudited // false),
        host: ($info.hostUri // "?") } ]
  | sort_by(.price)' <<<"$bids")"
if [ -n "$PROVIDER_DOMAIN" ]; then
  # Hosts look like https://provider.example.akash.pub:8443.
  table="$(jq -c --arg d "$PROVIDER_DOMAIN" '
    ($d | gsub("\\."; "\\.")) as $re
    | map(select(.host | test("^https://([^/:]+\\.)?" + $re + "(:[0-9]+)?/?$")))' <<<"$table")"
fi
# uact per block → USD per month (ACT ≈ $1, ~6s blocks)
jq -r '.[] | "  $\((.price * 432000 / 10000 | floor) / 100)/mo  audited=\(.audited)  \(.host)  \(.provider)"' <<<"$table"

if [ -n "$provider" ]; then
  pick="$(jq -c --arg p "$provider" 'map(select(.provider == $p)) | first // empty' <<<"$table")"
else
  pick="$(jq -c '(map(select(.audited)) | first) // first' <<<"$table")"
fi
[ -n "$pick" ] || { echo "no bid from ${provider:-a provider under ${PROVIDER_DOMAIN:-any domain}}; closing $dseq" >&2; api DELETE "/v1/deployments/$dseq" >/dev/null; exit 1; }
echo "accepting $(jq -r .host <<<"$pick")"

lease="$(api POST /v1/leases "$(jq -c --arg d "$dseq" '{leases: [{dseq: $d, gseq: .gseq, oseq: .oseq, provider: .provider}]}' <<<"$pick")")"
jq -e '.data // .deployment // .leases' <<<"$lease" >/dev/null 2>&1 || echo "lease response: $(head -c 400 <<<"$lease")" >&2

for _ in $(seq 1 60); do
  sleep 5
  status="$(api GET "/v1/deployments/$dseq" | jq -c '.data.leases[0].status.services // empty | map_values({available, total})')"
  [ -n "$status" ] && echo "  $status"
  [ -n "$status" ] && [ "$(jq 'all(.[]; .available == .total)' <<<"$status")" = true ] && break
done
echo "dseq=$dseq provider=$(jq -r .provider <<<"$pick")"
