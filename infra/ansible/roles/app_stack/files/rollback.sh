#!/usr/bin/env bash
set -euo pipefail

UNIBITE_DIR="${UNIBITE_DIR:-/opt/unibite}"
PREV_FILE="${UNIBITE_DIR}/state/previous"

if [[ $# -gt 1 ]]; then
  echo "Usage: $0 [image_ref]" >&2
  exit 2
fi

img=""
if [[ $# -eq 1 && -n "$1" ]]; then
  img="$1"
elif [[ -f "$PREV_FILE" ]]; then
  IFS= read -r img < "$PREV_FILE" || true
fi

if [[ -z "$img" ]]; then
  echo "Error: no rollback image specified and ${PREV_FILE} does not exist or is empty." >&2
  exit 2
fi

exec "$(dirname "$0")/deploy.sh" "$img"