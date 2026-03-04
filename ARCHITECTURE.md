# Akash Actions Runner — Architecture

## Overview

A controller that manages a pool of GitHub Actions self-hosted runners on Akash Network's decentralized compute marketplace. Instead of creating/destroying an Akash deployment per CI job (too slow, too expensive per-transaction), we maintain a **pool of warm leases** with persistent runners and use container hooks for per-job isolation.

## System Architecture

```
┌─────────────────────────────────────────────────────────┐
│                    GitHub Actions                        │
│  ┌─────────────┐  ┌─────────────┐  ┌─────────────┐     │
│  │ Workflow Job │  │ Workflow Job │  │ Workflow Job │     │
│  └──────┬──────┘  └──────┬──────┘  └──────┬──────┘     │
│         └────────────────┼────────────────┘             │
│                          │ Scale Set API (long-poll)    │
└──────────────────────────┼──────────────────────────────┘
                           │
                           ▼
┌──────────────────────────────────────────────────────────┐
│              akash-actions-controller (Go)                │
│                                                          │
│  ┌──────────────┐  ┌───────────────┐  ┌──────────────┐  │
│  │  Scale Set   │  │     Pool      │  │    Akash     │  │
│  │  Listener    │──│   Manager     │──│  Provisioner │  │
│  │  (GH API)    │  │  (warm pool)  │  │  (leases)    │  │
│  └──────────────┘  └───────────────┘  └──────────────┘  │
└──────────────────────────┬───────────────────────────────┘
                           │
            ┌──────────────┼──────────────┐
            ▼              ▼              ▼
       ┌─────────┐   ┌─────────┐   ┌─────────┐
       │ Lease 1  │   │ Lease 2  │   │ Lease 3  │
       │ (busy)   │   │ (idle)   │   │(starting)│
       └─────────┘   └─────────┘   └─────────┘
       Provider A     Provider B     Provider C
```

## Core Components

### 1. Scale Set Listener (`internal/listener/`)

Uses GitHub's [`actions/scaleset`](https://github.com/actions/scaleset) Go client (v0.1.0+, requires Go 1.25+) to receive job demand via long-polling.

- Creates a runner scale set with label `akash-runner`
- Long-polls for `JobAssigned` / `JobCompleted` messages
- Forwards events to the Pool Manager

### 2. Pool Manager (`internal/pool/`)

Manages a pool of warm Akash leases. Core of the hybrid architecture.

**Runner states:** `idle` → `busy` → `idle` (loop), with `provisioning`, `unhealthy`, `draining` as transitional states.

**Scaling logic:**
- `JobAssigned` + idle runner available → dispatch JIT config, mark busy
- `JobAssigned` + no idle runner → request scale-up from provisioner
- Runner idle > timeout → close lease (scale down)
- Health check fails → mark unhealthy, replace
- Always maintain at least `min_runners` warm

### 3. Akash Provisioner (`internal/provisioner/`)

Manages Akash lease lifecycle using `pkg.akt.dev/go` (chain-sdk).

**Lease creation flow:**
1. Generate SDL from template
2. `MsgCreateDeployment` + escrow deposit → blockchain
3. Wait for provider bids (up to 60s)
4. Select lowest-price bid
5. `MsgCreateLease` → blockchain
6. Upload manifest to provider (HTTP)
7. Wait for container running

**Lease teardown:** `MsgCloseDeployment` → recovers escrow deposit.

### 4. Runner Container (`docker/`)

A persistent Docker container running the GitHub Actions runner agent.

- **Pool mode** (default): Runner stays alive between jobs, accepts multiple jobs
- **Health endpoint**: HTTP on port 8080 for pool manager monitoring
- **Job isolation**: Container hooks + Docker-in-Docker for per-job isolation
- **Cleanup**: Workspace cleaned between jobs

## Key Design Decisions

### Why a pool instead of per-job deployments?
Each Akash deployment requires ~3 blockchain transactions ($0.005 gas) and 30-180s startup (bid auction + container pull). For 5-minute CI jobs, this overhead is unacceptable. The pool amortizes these costs across many jobs.

### Why persistent runners with container hooks?
Pool model needs runners that accept multiple jobs. Container hooks (`ACTIONS_RUNNER_CONTAINER_HOOKS`) provide per-job isolation by running each job in a fresh Docker container inside the persistent lease.

### Why Scale Set Client over webhooks?
The `actions/scaleset` Go client provides near-instant job notifications via long-polling. Webhooks are unreliable for scaling decisions. Both GitHub and ARC use this pattern.

### Why `pkg.akt.dev/go` instead of `akash-network/node`?
`akash-network/akash-api` was deprecated January 2026. `pkg.akt.dev/go` (chain-sdk) is the current, maintained Akash Go SDK.

## Configuration

All via environment variables:

| Variable | Default | Description |
|----------|---------|-------------|
| `GITHUB_TOKEN` | — | PAT for GitHub auth |
| `GITHUB_APP_CLIENT_ID` | — | GitHub App auth (alternative to PAT) |
| `GITHUB_APP_INSTALL_ID` | — | GitHub App installation ID |
| `GITHUB_APP_PRIVATE_KEY` | — | GitHub App private key (PEM) |
| `GITHUB_ORG` | — | Target GitHub organization |
| `GITHUB_REPOSITORY` | — | Target repo (alternative to org) |
| `SCALE_SET_NAME` | `akash-runner` | Scale set label |
| `RUNNER_IMAGE` | — | Docker image for runners |
| `RUNNER_CPU` | `4` | CPU units per runner |
| `RUNNER_MEMORY` | `8Gi` | Memory per runner |
| `RUNNER_STORAGE` | `20Gi` | Storage per runner |
| `AKASH_KEY_NAME` | `default` | Akash wallet key |
| `AKASH_CHAIN_ID` | `akashnet-2` | Akash chain ID |
| `AKASH_NODE` | `https://rpc.akashnet.net:443` | Akash RPC node |
| `AKASH_MAX_PRICE` | `1000` | Max uakt per block |
| `MIN_RUNNERS` | `0` | Minimum warm runners |
| `MAX_RUNNERS` | `10` | Maximum concurrent runners |
| `IDLE_TIMEOUT` | `15m` | Close idle runners after this |
| `HEALTH_INTERVAL` | `30s` | Health check frequency |

## Implementation Phases

### Phase 1: Manual Proof of Concept
Deploy a single runner to Akash manually. Verify it picks up and completes a GitHub Actions job.

### Phase 2: Automated Pool Controller
Wire up Scale Set Client + Akash chain-sdk. Automatic pool scaling based on job demand.

### Phase 3: Production Hardening + GPU
Provider health scoring, GPU runners, caching, failover, metrics.

### Phase 4: Product
GitHub App, dashboard, managed service.
