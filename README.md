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

Akash containers are unprivileged: `no_new_privs`, no user namespaces, and
on most providers AppArmor denies `mount`. So there is **no Docker daemon and
no BuildKit** (both need namespaces or mounts):

| Needed for | Instead |
| --- | --- |
| Image builds | `kaniko-build` sends the context to the build pool's `builder` service: [kaniko](https://github.com/osscontainertools/kaniko) behind a small HTTP front end (`builder/`). kaniko runs RUN steps directly as root in its own container, which Akash allows. Layer cache goes to a registry (`--cache-repo`). |
| Registry login, retagging | docker CLI + buildx without a daemon: `docker login` and `buildx imagetools` talk to registries directly. |
| Postgres in tests | Postgres 16 + PostGIS + pgvector binaries. Start a cluster with `initdb`/`pg_ctl` under `$RUNNER_TEMP`. |
| Container actions | Not supported. Use a binary instead (zizmor ships in the image). |

kaniko doesn't support every Dockerfile feature: `COPY --parents` is ignored
(list files explicitly) and `RUN --mount=type=cache` is skipped. A failed
build may leave the builder's filesystem dirty, so the builder exits after
one and Akash restarts it from the image.

Also in the runner image: docker CLI + buildx, gcloud (kubectl, GKE auth
plugin), helm 3, gh, yq, jq, shellcheck, zizmor, build-essential, python3.

## Pools

| Pool | Label | Default size |
| --- | --- | --- |
| `ci` | `akash-ci` | 2 runners × 4 CPU / 8 GiB / 40 GiB |
| `build` | `akash-build` | 2 runners × 2 CPU / 4 GiB, plus 2 kaniko builders × 4 CPU / 12 GiB / 60 GiB at `http://builder:9000` |
| `probe` | (none) | 1 × 2 CPU / 4 GiB: runs `probe.sh`, registers nothing |

Builds and deploys hold cloud credentials, so they get their own pool: a PR
job never shares a container with them.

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

Swap the GitHub token of a running pool (new token, or the old one expired):

```bash
GITHUB_RUNNER_TOKEN_FILE=~/path/to/new-token scripts/rotate-token.sh <dseq>
```

Images are `ghcr.io/baktun14/akash-actions-runner:sha-<commit>` (runner) and
`:builder-sha-<commit>` (builder), built by
`.github/workflows/build-runner-image.yaml` on every push.
`.github/workflows/test-akash-runner.yaml` is a manual smoke test for a pool.

Run one locally:

```bash
docker build -f docker/Dockerfile.runner -t akash-runner:dev docker/
docker run --rm -e GITHUB_RUNNER_TOKEN -e GITHUB_REPOSITORY=owner/repo \
  -e RUNNER_LABELS=local-test akash-runner:dev
```

The Go controller under `cmd/` and `internal/` is an earlier autoscaling
sketch and isn't used by the pools above.
