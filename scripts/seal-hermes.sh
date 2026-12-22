#!/usr/bin/env bash
# seal-hermes.sh — seal the hermes namespace's `hermes-secrets` Secret: the
# Teams bot credentials, the Teams user allowlist and the model API key.
#
#   ./scripts/seal-hermes.sh [env-file]          everything (default: ~/.hermes/.env)
#   ./scripts/seal-hermes.sh teams [env-file]    only the Teams values, merged into
#                                                the existing file (new bot, same model key)
#
# After re-sealing, bump `hermes/secrets-rev` in apps/hermes/deployment.yaml:
# the pod reads the Secret only at start.
#
# The env file needs CLIENT_ID, CLIENT_SECRET and TENANT_ID (as written by
# `teams app create --env`), with or without the TEAMS_ prefix. Also needed,
# from the file or the environment:
#   TEAMS_ALLOWED_USERS   comma-separated Entra object IDs (`teams status --verbose`)
#   DEEPSEEK_API_KEY      prompted for (hidden) when missing
# Plaintext never touches disk.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
OUT="$ROOT/apps/hermes/hermes-secrets-sealed.yaml"
MODE=all
if [ "${1:-}" = "teams" ]; then MODE=teams; shift; fi
ENV_FILE="${1:-$HOME/.hermes/.env}"
die() { echo "error: $*" >&2; exit 1; }

CTX="$(kubectl config current-context 2>/dev/null || true)"
[ "$CTX" = "oracle-cluster" ] || die "kubectl context is '$CTX', expected 'oracle-cluster'"
for c in kubeseal jq; do command -v "$c" >/dev/null || die "$c not found"; done
[ -r "$ENV_FILE" ] || die "cannot read $ENV_FILE"

# Value of KEY (or TEAMS_KEY) from the env file, else from the environment.
val() {
  local k v
  for k in "TEAMS_$1" "$1"; do
    v="$(sed -n "s/^$k=//p" "$ENV_FILE" | tail -n 1)"
    v="${v%\"}"; v="${v#\"}"
    [ -n "$v" ] && { printf '%s' "$v"; return; }
    [ -n "${!k:-}" ] && { printf '%s' "${!k}"; return; }
  done
  return 0
}

client_id="$(val CLIENT_ID)";         [ -n "$client_id" ] || die "CLIENT_ID missing in $ENV_FILE"
client_secret="$(val CLIENT_SECRET)"; [ -n "$client_secret" ] || die "CLIENT_SECRET missing in $ENV_FILE"
tenant_id="$(val TENANT_ID)";         [ -n "$tenant_id" ] || die "TENANT_ID missing in $ENV_FILE"
allowed="$(val ALLOWED_USERS)";       [ -n "$allowed" ] || die "set TEAMS_ALLOWED_USERS (Entra object IDs)"
seal() { kubeseal --controller-namespace=sealed-secrets --controller-name=sealed-secrets --format yaml "$@"; }

if [ "$MODE" = "teams" ]; then
  [ -s "$OUT" ] || die "$OUT does not exist yet: run without 'teams' first"
  jq -n --arg id "$client_id" --arg secret "$client_secret" --arg tenant "$tenant_id" --arg allowed "$allowed" \
    '{apiVersion: "v1", kind: "Secret", type: "Opaque",
      metadata: {name: "hermes-secrets", namespace: "hermes"},
      stringData: {TEAMS_CLIENT_ID: $id, TEAMS_CLIENT_SECRET: $secret, TEAMS_TENANT_ID: $tenant,
                   TEAMS_ALLOWED_USERS: $allowed}}' \
    | seal --merge-into "$OUT"
  echo "merged Teams values into ${OUT#"$ROOT/"}"
  exit 0
fi

deepseek="$(sed -n 's/^DEEPSEEK_API_KEY=//p' "$ENV_FILE" | tail -n 1)"
deepseek="${deepseek:-${DEEPSEEK_API_KEY:-}}"
if [ -z "$deepseek" ]; then
  read -r -s -p "DEEPSEEK_API_KEY: " deepseek; echo
fi
[ -n "$deepseek" ] || die "DEEPSEEK_API_KEY is empty"

jq -n --arg id "$client_id" --arg secret "$client_secret" --arg tenant "$tenant_id" \
      --arg allowed "$allowed" --arg deepseek "$deepseek" \
  '{apiVersion: "v1", kind: "Secret", type: "Opaque",
    metadata: {name: "hermes-secrets", namespace: "hermes"},
    stringData: {TEAMS_CLIENT_ID: $id, TEAMS_CLIENT_SECRET: $secret, TEAMS_TENANT_ID: $tenant,
                 TEAMS_ALLOWED_USERS: $allowed, DEEPSEEK_API_KEY: $deepseek}}' \
  | seal > "$OUT"
[ -s "$OUT" ] || die "kubeseal produced no output for $OUT"
echo "wrote ${OUT#"$ROOT/"}"
