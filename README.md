# Akash Actions Runner

Run GitHub Actions on decentralized compute. One line change, significantly cheaper.

```yaml
# Before (GitHub hosted — $0.012/min)
runs-on: ubuntu-latest

# After (Akash decentralized cloud — ~$0.001-0.005/min)
runs-on: [self-hosted, akash-runner]
```

## What is this?

A controller that manages a pool of GitHub Actions self-hosted runners on [Akash Network](https://akash.network) — a decentralized compute marketplace where providers compete on price.

**Why?**
- **Cost**: Akash compute is 3-10x cheaper than cloud providers
- **Decentralized**: No single point of failure, no vendor lock-in
- **Simple**: Change one line in your workflow
- **Open**: Fully open source

## Architecture

```
GitHub Actions → akash-actions-controller → Pool of warm Akash leases
  (job queued)     (manages runner pool)      (runners pick up jobs)
```

The controller uses GitHub's [Scale Set Client](https://github.com/actions/scaleset) to watch for queued jobs, then dispatches them to a pool of warm Akash deployments. Runners stay alive between jobs for fast pickup. Job isolation is handled via container hooks (Docker-in-Docker).

See [ARCHITECTURE.md](ARCHITECTURE.md) for the full technical design.

## Status

Under active development — Phase 1 (manual proof of concept).

## Quick Start (Phase 1 — Manual)

### Prerequisites
- Docker
- [Akash CLI](https://docs.akash.network/guides/cli)
- AKT tokens (testnet for dev, mainnet for production)
- GitHub Personal Access Token with `repo` scope

### 1. Build the runner image
```bash
make runner-image
make push-image
```

### 2. Configure and deploy to Akash
```bash
# Edit deploy/templates/runner.sdl.yaml with your GitHub org and runner token
# Then deploy:
make deploy-manual
```

### 3. Use in your workflow
```yaml
jobs:
  build:
    runs-on: [self-hosted, akash-runner]
    steps:
      - uses: actions/checkout@v4
      - run: npm test
```

## Roadmap

- [x] Architecture design
- [x] Runner Docker image (persistent pool mode)
- [x] Controller scaffold (pool manager, provisioner, listener)
- [x] Akash SDL template
- [ ] Phase 1: Manual deployment proof of concept
- [ ] Phase 2: Automated pool controller with Scale Set Client
- [ ] Phase 3: Production hardening + GPU runner support
- [ ] Phase 4: GitHub App, dashboard, managed service

## Project Structure

```
akash-actions-runner/
├── cmd/controller/main.go           # CLI entrypoint
├── internal/
│   ├── config/config.go             # Configuration (env vars)
│   ├── listener/listener.go         # GitHub Scale Set listener
│   ├── pool/manager.go              # Runner pool manager
│   └── provisioner/
│       ├── provisioner.go           # Akash lease lifecycle
│       └── sdl.go                   # SDL template generation
├── docker/
│   ├── Dockerfile.runner            # Runner image
│   └── entrypoint.sh               # Runner entrypoint
├── deploy/templates/runner.sdl.yaml # Akash deployment template
├── examples/workflow.yaml           # Example GitHub Actions workflow
├── go.mod
├── Makefile
├── ARCHITECTURE.md
└── README.md
```

## License

MIT
