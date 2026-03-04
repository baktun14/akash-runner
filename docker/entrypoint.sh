#!/bin/bash
set -euo pipefail

# ============================================================
# Akash Actions Runner — Entrypoint (Hybrid Pool Mode)
# ============================================================
# Supports three operating modes:
#   1. Pool mode (default) — persistent runner, accepts multiple jobs
#      via JIT configs sent by the controller. Stays alive between jobs.
#   2. JIT config mode — starts with a single JIT config, runs one job
#   3. Registration token mode — Phase 1 manual testing
# ============================================================

RUNNER_WORKDIR="${RUNNER_WORKDIR:-/home/runner/_work}"
RUNNER_MODE="${RUNNER_MODE:-pool}"
HEALTH_PORT="${HEALTH_PORT:-8080}"

# Track runner state for health checks
RUNNER_STATE="starting"

# --- Health Check Server ---
# Simple HTTP health endpoint for the pool manager to monitor
start_health_server() {
    while true; do
        echo -e "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n\r\n{\"status\":\"${RUNNER_STATE}\",\"runner\":\"${RUNNER_NAME:-unknown}\",\"mode\":\"${RUNNER_MODE}\"}" \
            | nc -l -p "${HEALTH_PORT}" -q 1 2>/dev/null || true
    done
}

# Start health server in background
start_health_server &
HEALTH_PID=$!

# --- Cleanup ---
cleanup() {
    echo "Received shutdown signal. Cleaning up..."
    RUNNER_STATE="shutting_down"
    kill $HEALTH_PID 2>/dev/null || true
    if [ -f ".runner" ]; then
        ./config.sh remove --token "${RUNNER_TOKEN:-}" 2>/dev/null || true
    fi
    echo "Runner removed. Exiting."
}

trap cleanup SIGINT SIGTERM

# --- Mode 1: Pool Mode (persistent runner) ---
if [ "${RUNNER_MODE}" = "pool" ]; then
    echo "============================================"
    echo "  Akash Actions Runner (Pool Mode)"
    echo "============================================"

    GITHUB_URL="${GITHUB_URL:-https://github.com}"
    RUNNER_NAME="${RUNNER_NAME:-akash-runner-$(hostname)}"
    RUNNER_LABELS="${RUNNER_LABELS:-akash-runner}"
    RUNNER_GROUP="${RUNNER_GROUP:-Default}"

    # Determine registration URL
    if [ -n "${GITHUB_REPOSITORY:-}" ]; then
        REG_URL="${GITHUB_URL}/${GITHUB_REPOSITORY}"
    elif [ -n "${GITHUB_ORG:-}" ]; then
        REG_URL="${GITHUB_URL}/${GITHUB_ORG}"
    else
        echo "ERROR: GITHUB_REPOSITORY or GITHUB_ORG must be set"
        exit 1
    fi

    if [ -z "${RUNNER_TOKEN:-}" ]; then
        echo "ERROR: RUNNER_TOKEN must be set for pool mode"
        exit 1
    fi

    echo "  Name:    ${RUNNER_NAME}"
    echo "  Labels:  ${RUNNER_LABELS}"
    echo "  URL:     ${REG_URL}"
    echo "  Mode:    Pool (persistent, multi-job)"
    echo "  Health:  http://0.0.0.0:${HEALTH_PORT}/health"
    echo "============================================"

    # Configure runner in NON-ephemeral mode (stays alive between jobs)
    ./config.sh \
        --url "${REG_URL}" \
        --token "${RUNNER_TOKEN}" \
        --name "${RUNNER_NAME}" \
        --labels "${RUNNER_LABELS}" \
        --runnergroup "${RUNNER_GROUP}" \
        --work "${RUNNER_WORKDIR}" \
        --unattended \
        --replace

    echo "Runner configured in pool mode. Starting..."
    RUNNER_STATE="idle"

    # Start runner (persistent: stays alive, picks up jobs continuously)
    ./run.sh &
    RUNNER_PID=$!

    # Wait for runner process
    wait $RUNNER_PID
    RESULT=$?

    echo "Runner process exited with code: ${RESULT}"
    exit $RESULT
fi

# --- Mode 2: JIT Config Mode (single job) ---
if [ -n "${RUNNER_JIT_CONFIG:-}" ]; then
    echo "Starting runner with JIT configuration..."
    RUNNER_STATE="running"
    ./run.sh --jitconfig "${RUNNER_JIT_CONFIG}"
    exit $?
fi

# --- Mode 3: Registration Token + Ephemeral (legacy/testing) ---
if [ -z "${RUNNER_TOKEN:-}" ]; then
    echo "ERROR: RUNNER_TOKEN, RUNNER_JIT_CONFIG, or RUNNER_MODE=pool must be set"
    exit 1
fi

GITHUB_URL="${GITHUB_URL:-https://github.com}"
RUNNER_NAME="${RUNNER_NAME:-akash-runner-$(hostname)}"
RUNNER_LABELS="${RUNNER_LABELS:-akash-runner}"
RUNNER_GROUP="${RUNNER_GROUP:-Default}"

if [ -n "${GITHUB_REPOSITORY:-}" ]; then
    REG_URL="${GITHUB_URL}/${GITHUB_REPOSITORY}"
elif [ -n "${GITHUB_ORG:-}" ]; then
    REG_URL="${GITHUB_URL}/${GITHUB_ORG}"
else
    echo "ERROR: GITHUB_REPOSITORY or GITHUB_ORG must be set"
    exit 1
fi

echo "============================================"
echo "  Akash Actions Runner (Ephemeral Mode)"
echo "============================================"
echo "  Name:    ${RUNNER_NAME}"
echo "  Labels:  ${RUNNER_LABELS}"
echo "  URL:     ${REG_URL}"
echo "============================================"

./config.sh \
    --url "${REG_URL}" \
    --token "${RUNNER_TOKEN}" \
    --name "${RUNNER_NAME}" \
    --labels "${RUNNER_LABELS}" \
    --runnergroup "${RUNNER_GROUP}" \
    --work "${RUNNER_WORKDIR}" \
    --ephemeral \
    --unattended \
    --replace

RUNNER_STATE="running"
./run.sh &
RUNNER_PID=$!

wait $RUNNER_PID
RESULT=$?

echo "Runner finished with exit code: ${RESULT}"
exit $RESULT
