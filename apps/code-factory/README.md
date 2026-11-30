# apps/code-factory — the agentic workflow platform

[artieeez/code-factory](https://github.com/artieeez/code-factory) at
`https://factory.artr.com.br`, one environment. Namespace `code-factory`, two Argo CD apps:
`code-factory` (path `platform/`: Postgres, server, dashboard, IngressRoute) and
`code-factory-workers` (path `workers/`: the generic worker and the release pool).

Workflows are bundles uploaded to the server, not images: one generic worker, `cf-worker`,
downloads and runs every workflow but CI. CI (`ci-pr`, `deploy-main`) runs on a worker tagged
`ci` on the maintainer's Mac, which has Docker (code-factory `deploy/README.md`).

| Workload | Image | Notes |
| --- | --- | --- |
| `cf-postgres` | `postgres:17.11` | StatefulSet, 5 Gi on `nfs-client` |
| `cf-server` | `cf-server` | NestJS on 4400; init container runs `prisma migrate deploy`; artifacts on PVC `cf-server-data`; config from env and Secret `cf-server` (no config file, code-factory AD-089) |
| `cf-dashboard` | `cf-dashboard` | static build behind nginx on 8080 |
| `cf-worker` | `cf-worker` | StatefulSet, one replica, `cf worker start` with tags `playwright,postgres`, 20 Gi volume for run folders, bundle cache and pnpm's store; a Postgres sidecar for code-factory's test runs. Requests: worker 250m CPU and 1Gi memory (limit 4Gi), sidecar 128Mi (limit 512Mi); the pod at most 4.5Gi. Token from Secret `cf-worker` (`./scripts/seal-code-factory.sh worker`) |
| `cf-release` | `cf-worker` | StatefulSet, one replica, `cf worker start` with tag `release`, dedicated: runs only cf-ci-worker's `release` workflow (a workflow repo's push to main: checks, then `pnpm push` with that repo's upload token; code-factory AD-119). 5 Gi volume. Requests 50m CPU and 384Mi (limit 1536Mi). Secret `cf-release`: `CF_WORKER_TOKEN` and one `CF_UPLOAD_TOKEN_<NAME>` per repo (`RELEASE_KEYS_DIR=<dir> ./scripts/seal-code-factory.sh release`). The upload tokens live only here: no PR code runs on this pod |

Image tags are bumped by artieeez/cf-ci-worker's `deploy-main` workflow after a push to
code-factory's `main`.

## Routing

`/api`, `/auth`, `/hooks`, `/w/`, `/health` and `/ready` go to the server, everything else to
the dashboard. No TinyAuth: people sign in through Pocket ID in the server itself, workers use
their `cfw_` tokens, and `/hooks/<instance>/<token>` must stay public for the GitHub and Linear
webhooks.

## First deploy

1. Pocket ID: add an OIDC client with callback `https://factory.artr.com.br/auth/callback`.
2. `./scripts/seal-code-factory.sh postgres`, `server` and `ocir`; commit the sealed files.
3. Let the platform sync and log in (the first sign-in is the admin). Add the Claude Code
   agent connection (**Plugins > Claude Code**).
4. GitHub: an admin makes the App on the dashboard (**Plugins > GitHub > Set up > Create on
   GitHub**, connection `github`, the name the workflow repos' `defaults.yaml` use), owned by
   artieeez, and installs it on `artieeez/code-factory`, `artieeez/artr-gitops`,
   `artieeez/cf-playground-dashboard` and the four workflow repos. Its key and webhook secret
   are sealed in the database with `CF_SECRETS_KEY`. Then, in the App's settings, set
   `checks` to read and write and subscribe to `push` (cf-ci-worker's PR check and
   deploy-main). Its PRs are the App bot's, so artieeez can approve them.
5. Linear: the server makes the connection `linear` from `LINEAR_API_KEY`,
   `LINEAR_WEBHOOK_SECRET` and `CF_LINEAR_HOOK_TOKEN` in `cf-server`. Point the Linear webhook
   at `https://factory.artr.com.br/hooks/linear/<token>`.
6. Workers (**Workers > New worker**): one token for the CI worker on the Mac (its `.env`),
   one for `cf-worker`, sealed with `./scripts/seal-code-factory.sh worker`.
7. Upload tokens (`cf workflow token create`), one per workflow repo, as that repo's secret
   `CF_UPLOAD_TOKEN` with the variable `CF_SERVER`. Each repo's first push makes each
   workflow's `default` instance; set the params that have no default on the instance page.

## Changing the server's config

The server reads no config file (code-factory AD-089). Sign-in (`CF_OIDC_*`) and the plugins'
env connections (`LINEAR_*`, `CF_LINEAR_HOOK_TOKEN`) come from env in
`platform/server/deployment.yaml` and Secret `cf-server`; a workflow instance's params are set
on the dashboard or with `cf instance apply`. The image sets `CF_HOST=0.0.0.0`, so the server refuses to start
without `CF_OIDC_ISSUER`.

The server reads its env only at start. When you change Secret `cf-server`, bump
`code-factory/config-rev` on the deployment in the same commit, so Argo CD rolls the pod.
