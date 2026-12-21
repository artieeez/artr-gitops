# apps/hermes — Hermes Agent on Microsoft Teams (proof of concept)

[Hermes Agent](https://github.com/NousResearch/hermes-agent) gateway with the Teams platform, at
`https://hermes.artr.com.br/api/messages`. Namespace `hermes`, Argo CD app `hermes` (path `apps/hermes`).

| Workload | Image | Notes |
| --- | --- | --- |
| `hermes` | `docker.io/nousresearch/hermes-agent:v1.0.8` | public image (Docker Hub), arm64, about 1.4 GB; one replica only |

## What lives where

| What | Where | In git? |
| --- | --- | --- |
| Model, platforms, write approvals | `configmap.yaml` → `config.yaml` | yes |
| Agent identity | `configmap.yaml` → `SOUL.md` | yes |
| Teams credentials, user allowlist, model key | `hermes-secrets-sealed.yaml` | sealed |
| Sessions, `state.db`, memories, skills, logs | PVC `hermes-data` (`nfs-client`) | no |

The `seed` initContainer copies `config.yaml` and `SOUL.md` into the volume on every boot, so changes made
inside the pod do not survive a restart. Change the ConfigMap and restart the pod.

The IngressRoute is public (no TinyAuth) and routes only `/api/messages`. Hermes accepts only requests signed
by the Bot Framework and ignores users outside `TEAMS_ALLOWED_USERS`.

## First deploy

1. `./scripts/seal-hermes.sh` writes `hermes-secrets-sealed.yaml` (needs the `oracle-cluster` kubectl context,
   the env file written by `teams app create --env`, `TEAMS_ALLOWED_USERS` and a DeepSeek key). Commit it
   with, or before, the Application: the pod cannot start without the Secret.
2. Merge. Argo CD creates the namespace, Reflector copies the wildcard cert, the pod boots (two to three
   minutes the first time).
3. Point the bot at the endpoint:
   `teams app update --id <teamsAppId> --endpoint "https://hermes.artr.com.br/api/messages"`.
4. Check: `kubectl -n hermes logs deploy/hermes | grep teams` should show
   `[teams] Webhook server listening on ... :3978/api/messages`.

## Removing it

Delete `argocd/applications/hermes.yaml` and `apps/hermes/`, the `hermes` entries in
`infrastructure/namespaces/namespaces.yaml` and `cert-manager/wildcard-certificates.yaml`, and
`scripts/seal-hermes.sh`. The PVC data stays on the NFS volume (reclaim policy Retain).
