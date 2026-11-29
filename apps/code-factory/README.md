# apps/code-factory — the agentic workflow platform

[artieeez/code-factory](https://github.com/artieeez/code-factory) at
`https://factory.artr.com.br`, one environment. Namespace `code-factory`, one Argo CD app,
`code-factory` (path `platform/`): Postgres, server, dashboard, IngressRoute.

Workers no longer run as their own images or StatefulSets: code-factory bundles them and loads
them at runtime.

| Workload | Image | Notes |
| --- | --- | --- |
| `cf-postgres` | `postgres:17.11` | StatefulSet, 5 Gi on `nfs-client` |
| `cf-server` | `cf-server` | NestJS on 4400; init container runs `prisma migrate deploy`; artifacts on PVC `cf-server-data`; config from env and Secret `cf-server` (no config file, code-factory AD-089) |
| `cf-dashboard` | `cf-dashboard` | static build behind nginx on 8080 |

Image tags are bumped by code-factory's `deploy.yml` after CI passes on `main`.

## Routing

`/api`, `/auth`, `/hooks`, `/w/`, `/health` and `/ready` go to the server, everything else to
the dashboard. No TinyAuth: people sign in through Pocket ID in the server itself, workers use
their `cfw_` tokens, and `/hooks/<instance>/<token>` must stay public for the GitHub and Linear
webhooks.

## First deploy

1. Pocket ID: add an OIDC client with callback `https://factory.artr.com.br/auth/callback`.
2. `./scripts/seal-code-factory.sh postgres`, `server` and `ocir`; commit the sealed files.
3. Let the platform sync and log in; add agent accounts on the Accounts page.
4. GitHub: an admin makes the App on the dashboard (**Integrations > GitHub > Set up >
   Create on GitHub**, instance `github`), owned by artieeez, and installs it on
   `artieeez/code-factory`, `artieeez/cf-playground-dashboard` and `artieeez/artr-gitops`.
   Its key and webhook secret are sealed in the database with `CF_SECRETS_KEY`. Then, in the
   App's settings, set `checks` to read and write (cf-ci-worker's PR check). Its PRs are the
   App bot's, so artieeez can approve them.
5. Linear: seal `LINEAR_*` and `LINEAR_HOOK_TOKEN` into `cf-server`; the server makes one
   `linear` instance from them. Point the Linear webhook at
   `https://factory.artr.com.br/hooks/linear/<token>`, and bind each workflow's slots and
   settings on the dashboard.

## Changing the server's config

The server reads no config file (code-factory AD-089). Sign-in (`CF_OIDC_*`) and the plugins'
default instances (`LINEAR_*`, `CF_LINEAR_HOOK_TOKEN`) come from env in
`platform/server/deployment.yaml` and Secret `cf-server`; workflow bindings and settings are
set on the dashboard. The image sets `CF_HOST=0.0.0.0`, so the server refuses to start
without `CF_OIDC_ISSUER`.

The server reads its env only at start. When you change Secret `cf-server`, bump
`code-factory/config-rev` on the deployment in the same commit, so Argo CD rolls the pod.
