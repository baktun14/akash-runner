#!/usr/bin/env bash
# Swaps the GitHub token of a running pool without a new deployment:
# Console patches the runner service's env and the provider restarts it.
#
#   scripts/rotate-token.sh <dseq>
#
# Env: AKASH_API_KEY(_FILE), GITHUB_RUNNER_TOKEN(_FILE) — the new token.
set -euo pipefail

dseq="${1:?usage: rotate-token.sh <dseq>}"
read_secret() {
  local name="$1" file_var="${1}_FILE"
  if [ -n "${!name:-}" ]; then printf '%s' "${!name}"
  elif [ -n "${!file_var:-}" ]; then tr -d '\r\n' <"${!file_var}"
  fi
}
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
api_key="$(read_secret AKASH_API_KEY)"
token="$(read_secret GITHUB_RUNNER_TOKEN)"
[ -n "$api_key" ] && [ -n "$token" ] || { echo "AKASH_API_KEY and GITHUB_RUNNER_TOKEN (or *_FILE) are required" >&2; exit 1; }
printf 'x-api-key: %s\n' "$api_key" >"$work/auth"
jq -nc --arg t "$token" '{data: {services: {runner: {env: {GITHUB_RUNNER_TOKEN: $t}}}}}' >"$work/body"
chmod 600 "$work/auth" "$work/body"

code="$(curl -sS -o "$work/resp" -w '%{http_code}' -X PATCH \
  "https://console-api.akash.network/v1/deployments/$dseq" \
  -H @"$work/auth" -H "Content-Type: application/json" --data @"$work/body")"
if [ "$code" != 200 ]; then
  echo "PATCH failed: HTTP $code $(jq -c '{error, message, code}' "$work/resp" 2>/dev/null)" >&2
  exit 1
fi
echo "token updated on $dseq (manifest $(jq -r '.data.manifestVersion // "?"' "$work/resp")); runners restart with it"
