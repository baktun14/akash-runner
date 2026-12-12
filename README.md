# Akash Actions Runner

GitHub Actions self-hosted runners on [Akash](https://akash.network), for
jobs that would otherwise spend GitHub-hosted minutes.

```yaml
runs-on: akash-ci   # a pool's label
```

## How it works

Each Akash replica runs `docker/supervisor.sh` as PID 1. It loops:

1. Mints a [just-in-time runner config](https://docs.github.com/en/rest/actions/self-hosted-runners#create-configuration-for-a-just-in-time-runner-for-an-organization)
   with a fine-grained token.
2. Runs exactly one job as the `runner` user (no sudo).
3. Kills what the job left running, wipes its home and temp files, repeats.

The token stays in a root-only file. Jobs can't read it, and the JIT config
reaches the runner on stdin, never argv. Offline runners from dead replicas
are removed on startup, and a replica deregisters its runner on SIGTERM.

Akash containers are unprivileged, so there is **no Docker daemon**:

| Needed for | Instead of Docker |
| --- | --- |
| Image builds | Rootless BuildKit (`ENABLE_BUILDKIT=true`) on `tcp://127.0.0.1:1234`, exported as `BUILDKIT_HOST`. Use `docker/setup-buildx-action` with `driver: remote`. `docker login` and `buildx imagetools` work without a daemon. |
| Postgres in tests | Postgres 16 + PostGIS + pgvector binaries. Start a cluster with `initdb`/`pg_ctl` under `$RUNNER_TEMP`. |
| Container actions | Not supported. Use a binary instead (zizmor ships in the image). |

Rootless BuildKit needs a provider whose containers aren't `no_new_privs`
and allow user namespaces (Kubernetes' default unconfined seccomp). Check a
provider with the probe pool first.

Also in the image: docker CLI + buildx, gcloud (kubectl, GKE auth plugin),
helm 3, gh, yq, jq, shellcheck, zizmor, build-essential, python3.

## Pools

| Pool | Label | Default size | BuildKit |
| --- | --- | --- | --- |
| `ci` | `akash-ci` | 2 × 4 CPU / 8 GiB / 40 GiB | no |
| `build` | `akash-build` | 2 × 4 CPU / 12 GiB / 100 GiB | yes, cache kept across jobs |
| `probe` | (none) | 1 × 2 CPU / 4 GiB | runs `probe.sh`, registers nothing |

Builds and deploys hold cloud credentials, so they get their own pool: a PR
job never shares a container (or the BuildKit cache) with them.

## Deploy

The GitHub token is fine-grained: resource owner = the org, permission
*Organization → Self-hosted runners: read and write*, nothing else.

```bash
export AKASH_API_KEY_FILE=~/path/to/akash-key GITHUB_RUNNER_TOKEN_FILE=~/path/to/gh-token

scripts/deploy-pool.sh probe               # check a provider first
bun scripts/lease-logs.ts <dseq>           # read the probe's report
scripts/deploy-pool.sh ci --provider akash1...
scripts/deploy-pool.sh build --provider akash1...
```

The image is `ghcr.io/baktun14/akash-actions-runner:sha-<commit>`, built by
`.github/workflows/build-runner-image.yaml` on every push (`latest` on main).
`.github/workflows/test-akash-runner.yaml` is a manual smoke test for a pool.

Run one locally (needs unconfined seccomp, like a Kubernetes pod):

```bash
docker build -f docker/Dockerfile.runner -t akash-runner:dev docker/
docker run --rm --security-opt seccomp=unconfined -e GITHUB_RUNNER_TOKEN \
  -e GITHUB_REPOSITORY=owner/repo -e RUNNER_LABELS=local-test -e ENABLE_BUILDKIT=true akash-runner:dev
```

The Go controller under `cmd/` and `internal/` is an earlier autoscaling
sketch and isn't used by the pools above.
