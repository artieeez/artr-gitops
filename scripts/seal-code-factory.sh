#!/usr/bin/env bash
# seal-code-factory.sh — seal code-factory's Secrets (namespace code-factory):
#   cf-postgres        password + url (DATABASE_URL) for the server's database
#   cf-server          CF_SECRETS_KEY, OIDC_CLIENT_ID, OIDC_CLIENT_SECRET, and the plugin
#                      secrets once factory.yaml enables them (LINEAR_*, GITHUB_*)
#   cf-worker          CF_WORKER_TOKEN of the generic worker (Workers page / `cf worker create`);
#                      no GitHub key, the server mints the worker's tokens with the App's (AD-072).
#                      Also one CF_UPLOAD_TOKEN_<NAME> per workflow repo, for cf-ci-worker's
#                      `release` workflow (code-factory AD-119): every live key is kept, and
#                      WORKER_KEYS_DIR=<dir> adds or replaces CF_UPLOAD_TOKEN_* keys from its
#                      files (the file's name is the key, its content the value, read by jq,
#                      never on a command line; other files there are skipped).
#   ocir-pull          OCIR pull credentials, copied from coding-box's live Secret
#
#   ./scripts/seal-code-factory.sh                 all four
#   ./scripts/seal-code-factory.sh postgres|server|worker|ocir
#
# Values come from the live code-factory Secret first, so a re-seal loses nothing. Missing
# ones are generated (postgres password, CF_SECRETS_KEY) or prompted (hidden); an empty answer
# to an optional key leaves it out. ROTATE=1 prompts for every prompted key again.
# CF_SECRETS_KEY is never rotated here: a new key cannot open the agent accounts the old one
# sealed. Plaintext lives only in a temp dir removed on exit.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT_DIR="$ROOT/apps/code-factory"
NS=code-factory
die() { echo "error: $*" >&2; exit 1; }

CTX="$(kubectl config current-context 2>/dev/null || true)"
[ "$CTX" = "oracle-cluster" ] || die "kubectl context is '$CTX', expected 'oracle-cluster'"
command -v kubeseal >/dev/null || die "kubeseal not found"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

WHAT="${1:-all}"
case "$WHAT" in all|postgres|server|worker|ocir) ;; *) die "unknown target '$WHAT' (all|postgres|server|worker|ocir)" ;; esac

secret_json() { kubectl -n "$1" get secret "$2" -o json 2>/dev/null || true; }
key_of() { jq -r --arg k "$2" '.data[$k] // empty' <<<"$1" | base64 -d; }

seal() { # seal OUT_FILE  (Secret JSON on stdin)
  kubeseal --controller-namespace=sealed-secrets --controller-name=sealed-secrets \
    --format yaml > "$1"
  [ -s "$1" ] || die "kubeseal produced no output for $1"
  echo "wrote ${1#"$ROOT/"}"
}

# value LIVE_JSON KEY required|optional -> the live value, else a hidden prompt
value() {
  local live="$1" key="$2" need="$3" v=""
  [ "${ROTATE:-0}" = 1 ] || v="$(key_of "$live" "$key")"
  if [ -z "$v" ]; then
    read -r -s -p "$key ($need): " v </dev/tty; echo >&2
    [ -n "$v" ] || [ "$need" = optional ] || die "$key is required"
  fi
  printf '%s' "$v"
}

# secret NAME DIR KEY=VALUE... -> sealed file, skipping empty values
secret() {
  local name="$1" dir="$2"; shift 2
  local args=()
  for kv in "$@"; do [ -n "${kv#*=}" ] && args+=("--from-literal=$kv"); done
  kubectl create secret generic "$name" -n "$NS" "${args[@]}" --dry-run=client -o json \
    | seal "$dir/$name-sealed.yaml"
}

seal_postgres() {
  local live pw
  live="$(secret_json "$NS" cf-postgres)"
  pw="$(key_of "$live" password)"
  [ -n "$pw" ] || pw="$(openssl rand -hex 24)"
  secret cf-postgres "$OUT_DIR/platform/postgres" \
    "password=$pw" "url=postgresql://cf:$pw@cf-postgres.code-factory.svc.cluster.local:5432/cf"
}

seal_server() {
  local live key
  live="$(secret_json "$NS" cf-server)"
  key="$(key_of "$live" CF_SECRETS_KEY)"
  [ -n "$key" ] || key="$(openssl rand -base64 32)"
  secret cf-server "$OUT_DIR/platform/server" \
    "CF_SECRETS_KEY=$key" \
    "OIDC_CLIENT_ID=$(value "$live" OIDC_CLIENT_ID required)" \
    "OIDC_CLIENT_SECRET=$(value "$live" OIDC_CLIENT_SECRET required)" \
    "LINEAR_TEAM=$(value "$live" LINEAR_TEAM optional)" \
    "LINEAR_HOOK_TOKEN=$(value "$live" LINEAR_HOOK_TOKEN optional)" \
    "LINEAR_API_KEY=$(value "$live" LINEAR_API_KEY optional)" \
    "LINEAR_WEBHOOK_SECRET=$(value "$live" LINEAR_WEBHOOK_SECRET optional)" \
    "GITHUB_APP_ID=$(value "$live" GITHUB_APP_ID optional)" \
    "GITHUB_INSTALLATION_ID=$(value "$live" GITHUB_INSTALLATION_ID optional)" \
    "GITHUB_APP_SLUG=$(value "$live" GITHUB_APP_SLUG optional)" \
    "GITHUB_HOOK_TOKEN=$(value "$live" GITHUB_HOOK_TOKEN optional)" \
    "GITHUB_APP_PRIVATE_KEY=$(value "$live" GITHUB_APP_PRIVATE_KEY optional)" \
    "GITHUB_WEBHOOK_SECRET=$(value "$live" GITHUB_WEBHOOK_SECRET optional)"
}

seal_worker() {
  local live data dir="${WORKER_KEYS_DIR:-}" f k
  live="$(secret_json "$NS" cf-worker)"
  if [ -n "$live" ]; then data="$(jq -c '.data // {}' <<<"$live")"; else data='{}'; fi
  if ! jq -e 'has("CF_WORKER_TOKEN")' <<<"$data" >/dev/null; then
    data="$(jq -c --arg v "$(value "" CF_WORKER_TOKEN required)" '. + {CF_WORKER_TOKEN: ($v | @base64)}' <<<"$data")"
  fi
  if [ -n "$dir" ]; then
    [ -d "$dir" ] || die "WORKER_KEYS_DIR $dir is not a directory"
    for f in "$dir"/CF_UPLOAD_TOKEN_*; do
      [ -f "$f" ] || continue
      k="$(basename "$f")"
      [[ "$k" =~ ^CF_UPLOAD_TOKEN_[A-Z0-9_]{1,40}$ ]] || die "unexpected key file '$k' in $dir"
      data="$(jq -c --arg k "$k" --rawfile v "$f" '. + {($k): ($v | rtrimstr("\n") | @base64)}' <<<"$data")"
      echo "key $k from $dir"
    done
  fi
  echo "cf-worker keys: $(jq -r 'keys | join(" ")' <<<"$data")"
  jq -n --argjson d "$data" \
    '{apiVersion: "v1", kind: "Secret", type: "Opaque", metadata: {name: "cf-worker", namespace: "code-factory"}, data: $d}' \
    | seal "$OUT_DIR/workers/worker/cf-worker-sealed.yaml"
}

seal_ocir() {
  local src
  src="$(secret_json coding-box ocir-pull)"
  [ -n "$src" ] || die "no live coding-box/ocir-pull Secret to copy"
  jq '{apiVersion, kind, type, data, metadata: {name: "ocir-pull", namespace: "code-factory"}}' <<<"$src" \
    | seal "$OUT_DIR/platform/ocir-pull-sealed.yaml"
}

case "$WHAT" in
  all) seal_postgres; seal_server; seal_worker; seal_ocir ;;
  postgres) seal_postgres ;;
  server) seal_server ;;
  worker) seal_worker ;;
  ocir) seal_ocir ;;
esac
