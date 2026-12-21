#!/usr/bin/env bash
# Fail on any `image:` whose name has no registry host (used by CI and pre-commit).
# The nodes run CRI-O with short-name mode "enforcing": an unqualified name such
# as `nginx:1.27` or `org/app:tag` is ambiguous there and the pod never starts
# (ImageInspectError). Write `docker.io/library/nginx:1.27`, `docker.io/org/app:tag`.
#
#   scripts/ci-image-names.sh [file…]     default: every tracked *.yaml
#   scripts/ci-image-names.sh --selftest
set -euo pipefail

# Prints the names in "file:line:name" input that lack a registry host: the
# first path segment must contain a dot or a port, or be `localhost`.
unqualified() {
  awk -F'\t' '{
    n = split($2, seg, "/")
    if (n < 2 || !(seg[1] ~ /[.:]/ || seg[1] == "localhost")) print $1 ": " $2
  }'
}

# "file:line<TAB>name" for every `image: name` (also `- image: name`), quotes stripped.
images() {
  grep -HnE '^[[:space:]]*(-[[:space:]]+)?image:[[:space:]]+[^[:space:]#]' "$@" \
    | sed -E 's/^([^:]+:[0-9]+):[[:space:]]*(-[[:space:]]+)?image:[[:space:]]+/\1\t/; s/[[:space:]]+#.*$//; s/["'\'']//g' || true
}

if [ "${1:-}" = "--selftest" ]; then
  t="$(mktemp)"; trap 'rm -f "$t"' EXIT
  printf '%s\n' \
    'image: nginx:1.27' \
    '  - image: org/app:v1' \
    '    image: "docker.io/org/app:v1"' \
    '    image: vcp.ocir.io/ns/app:sha-abc  # pinned' \
    '    image: localhost:5000/app' \
    '    image: ghcr.io/org/app@sha256:abc' > "$t"
  got="$(images "$t" | unqualified | sed -E 's/^.*: //' | tr '\n' ' ')"
  [ "$got" = "nginx:1.27 org/app:v1 " ] || { echo "selftest failed: got '$got'" >&2; exit 1; }
  echo "selftest ok"; exit 0
fi

cd "$(git rev-parse --show-toplevel)"
if [ "$#" -gt 0 ]; then
  files=("$@")
else
  files=()
  while IFS= read -r f; do files+=("$f"); done < <(git ls-files '*.yaml')
fi
[ "${#files[@]}" -gt 0 ] || exit 0

bad="$(images "${files[@]}" | unqualified)"
if [ -n "$bad" ]; then
  echo "$bad" >&2
  echo "error: image names above have no registry host (e.g. docker.io/); CRI-O rejects them" >&2
  exit 1
fi
echo "image names: all fully qualified"
