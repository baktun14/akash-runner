#!/bin/bash
set -euo pipefail

# ============================================================
# Deploy Akash Runner via Console API (Managed Wallet)
# ============================================================
# Usage:
#   1. Copy .env.example to .env and add your API key
#   2. ./scripts/deploy.sh
#
# Prerequisites:
#   - Akash Console account with funded managed wallet
#   - API key from https://console.akash.network/user/api-keys
#   - GHCR image must be public
# ============================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"

# Load .env file if it exists
if [ -f "$REPO_ROOT/.env" ]; then
    echo "==> Loading .env file..."
    set -a
    source "$REPO_ROOT/.env"
    set +a
fi

API_BASE="https://console-api.akash.network/v1"
DEPOSIT="${DEPOSIT:-5}" # USD deposit amount

# Sanitize env vars (remove trailing whitespace/carriage returns)
AKASH_API_KEY=$(echo -n "${AKASH_API_KEY:-}" | tr -d '\r\n\t ')

# --- Validate ---
if [ -z "${AKASH_API_KEY:-}" ]; then
    echo "ERROR: AKASH_API_KEY is not set"
    echo ""
    echo "1. Copy .env.example to .env:"
    echo "   cp .env.example .env"
    echo ""
    echo "2. Add your API key from: https://console.akash.network/user/api-keys"
    exit 1
fi

# --- Step 0: Get a fresh runner registration token ---
echo "==> Getting runner registration token from GitHub..."
if [ -z "${GITHUB_TOKEN:-}" ]; then
    # Try gh CLI
    if command -v gh &>/dev/null; then
        RUNNER_TOKEN=$(gh api repos/baktun14/akash-runner/actions/runners/registration-token --method POST --jq '.token')
    else
        echo "ERROR: GITHUB_TOKEN not set and gh CLI not available"
        exit 1
    fi
else
    RUNNER_TOKEN=$(curl -s -X POST \
        -H "Authorization: token ${GITHUB_TOKEN}" \
        -H "Accept: application/vnd.github+json" \
        "https://api.github.com/repos/baktun14/akash-runner/actions/runners/registration-token" \
        | jq -r '.token')
fi

if [ -z "$RUNNER_TOKEN" ] || [ "$RUNNER_TOKEN" = "null" ]; then
    echo "ERROR: Failed to get runner registration token"
    exit 1
fi
echo "    Token: ${RUNNER_TOKEN:0:8}..."

# --- Step 1: Build SDL ---
echo "==> Building SDL..."

SDL=$(cat <<SDLEOF
version: "2.0"

services:
  runner:
    image: ghcr.io/baktun14/akash-actions-runner:latest
    env:
      - RUNNER_TOKEN=${RUNNER_TOKEN}
      - GITHUB_REPOSITORY=baktun14/akash-runner
      - GITHUB_URL=https://github.com
      - RUNNER_NAME=akash-runner-001
      - RUNNER_LABELS=akash-runner,self-hosted,linux,x64
      - RUNNER_GROUP=Default
      - RUNNER_WORKDIR=/home/runner/_work
      - RUNNER_MODE=pool
    expose:
      - port: 8080
        as: 8080
        to:
          - global: true

profiles:
  compute:
    runner:
      resources:
        cpu:
          units: 4
        memory:
          size: 8Gi
        storage:
          - size: 20Gi

  placement:
    dcloud:
      pricing:
        runner:
          denom: uakt
          amount: 10000

deployment:
  runner:
    dcloud:
      profile: runner
      count: 1
SDLEOF
)

# --- Step 2: Create deployment ---
echo "==> Creating deployment (deposit: \$${DEPOSIT})..."

# Escape SDL for JSON
SDL_JSON=$(echo "$SDL" | jq -Rs .)

DEPLOY_RESPONSE=$(curl -s -X POST "${API_BASE}/deployments" \
    -H "Content-Type: application/json" \
    -H "x-api-key: ${AKASH_API_KEY}" \
    -d "{\"data\":{\"sdl\":${SDL_JSON},\"deposit\":${DEPOSIT}}}")

echo "$DEPLOY_RESPONSE" | jq .

# Extract dseq and manifest
DSEQ=$(echo "$DEPLOY_RESPONSE" | jq -r '.data.dseq // empty')
MANIFEST=$(echo "$DEPLOY_RESPONSE" | jq -r '.data.manifest // empty')

if [ -z "$DSEQ" ]; then
    echo "ERROR: Failed to create deployment"
    echo "$DEPLOY_RESPONSE" | jq .
    exit 1
fi

echo "    DSEQ: $DSEQ"
echo "    Deployment created! Waiting for bids..."

# --- Step 3: Poll for bids ---
echo "==> Polling for bids..."
BID_FOUND=""
for i in $(seq 1 20); do
    sleep 3
    BIDS_RESPONSE=$(curl -s -X GET "${API_BASE}/bids?dseq=${DSEQ}" \
        -H "x-api-key: ${AKASH_API_KEY}")

    BID_COUNT=$(echo "$BIDS_RESPONSE" | jq -r '.data | length // 0')

    if [ "$BID_COUNT" -gt 0 ]; then
        echo "    Found $BID_COUNT bid(s)!"
        echo "$BIDS_RESPONSE" | jq '.data[] | {provider: .bid.id.provider, price: .bid.price}'
        BID_FOUND="true"
        break
    fi
    echo "    Attempt $i/20 — no bids yet..."
done

if [ -z "$BID_FOUND" ]; then
    echo "ERROR: No bids received after 60 seconds"
    echo "Closing deployment..."
    curl -s -X DELETE "${API_BASE}/deployments/${DSEQ}" \
        -H "x-api-key: ${AKASH_API_KEY}" | jq .
    exit 1
fi

# Select lowest price bid
PROVIDER=$(echo "$BIDS_RESPONSE" | jq -r '.data[0].bid.id.provider')
GSEQ=$(echo "$BIDS_RESPONSE" | jq -r '.data[0].bid.id.gseq')
OSEQ=$(echo "$BIDS_RESPONSE" | jq -r '.data[0].bid.id.oseq')

echo "    Selected provider: $PROVIDER"

# --- Step 4: Accept bid + create lease + send manifest ---
echo "==> Accepting bid and creating lease..."

# Use the manifest returned by the deployment API, not the raw SDL
MANIFEST_JSON=$(echo "$MANIFEST" | jq -Rs .)

LEASE_RESPONSE=$(curl -s -X POST "${API_BASE}/leases" \
    -H "Content-Type: application/json" \
    -H "x-api-key: ${AKASH_API_KEY}" \
    -d "{
        \"manifest\": ${MANIFEST_JSON},
        \"leases\": [{
            \"dseq\": \"${DSEQ}\",
            \"gseq\": ${GSEQ},
            \"oseq\": ${OSEQ},
            \"provider\": \"${PROVIDER}\"
        }]
    }")

echo "$LEASE_RESPONSE" | jq .

# --- Step 5: Check status ---
echo "==> Waiting for runner to start..."
for i in $(seq 1 30); do
    sleep 5
    STATUS=$(curl -s -X GET "${API_BASE}/deployments/${DSEQ}" \
        -H "x-api-key: ${AKASH_API_KEY}")

    STATE=$(echo "$STATUS" | jq -r '.leases[0].status // "unknown"' 2>/dev/null || echo "pending")
    echo "    Attempt $i/30 — status: $STATE"

    if [ "$STATE" = "active" ]; then
        echo ""
        echo "============================================"
        echo "  Runner deployed successfully!"
        echo "============================================"
        echo "  DSEQ:     $DSEQ"
        echo "  Provider: $PROVIDER"
        echo "  Status:   active"
        echo ""
        echo "  Check GitHub: https://github.com/baktun14/akash-runner/settings/actions/runners"
        echo ""
        echo "  To close: curl -X DELETE ${API_BASE}/deployments/${DSEQ} -H 'x-api-key: \$AKASH_API_KEY'"
        echo "============================================"
        exit 0
    fi
done

echo ""
echo "Deployment created but runner may still be starting."
echo "DSEQ: $DSEQ"
echo "Check status: curl -s ${API_BASE}/deployments/${DSEQ} -H 'x-api-key: \$AKASH_API_KEY' | jq ."
echo "Check runners: https://github.com/baktun14/akash-runner/settings/actions/runners"
