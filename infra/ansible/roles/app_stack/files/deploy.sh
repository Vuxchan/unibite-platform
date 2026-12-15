#!/usr/bin/env bash
set -euo pipefail

# a. Kiểm tra đúng 1 tham số <image_ref> và validate định dạng ở ranh giới tin cậy
if [[ $# -ne 1 || -z "$1" ]]; then
  echo "Usage: $0 <image_ref>" >&2
  exit 2
fi

image="$1"
[[ "$image" =~ ^[a-z0-9./:_-]+:[A-Za-z0-9._-]+$ ]] || { echo "invalid image ref: $image" >&2; exit 2; }

UNIBITE_DIR="${UNIBITE_DIR:-/opt/unibite}"
SECRET_NAME="${SECRET_NAME:-$(cat "$UNIBITE_DIR/secret_name" 2>/dev/null || true)}"
HEALTH_TIMEOUT="${HEALTH_TIMEOUT:-60}"
SKIP_SECRET_FETCH="${SKIP_SECRET_FETCH:-0}"

ENV_FILE="${UNIBITE_DIR}/.env"
STATE_DIR="${UNIBITE_DIR}/state"
PREV_FILE="${STATE_DIR}/previous"
HISTORY_LOG="${STATE_DIR}/history.log"

mkdir -p "$STATE_DIR"
exec 9>"$STATE_DIR/.lock"
flock -n 9 || { echo "another deploy is running" >&2; exit 2; }

# b. Đọc .env hiện tại: lấy INTERNAL_IP và APP_IMAGE (current) nếu có
INTERNAL_IP="${INTERNAL_IP:-}"
APP_IMAGE=""
if [[ -f "$ENV_FILE" ]]; then
  # shellcheck disable=SC1090
  source "$ENV_FILE"
fi
current="${APP_IMAGE:-}"

HEALTH_URL="${HEALTH_URL:-http://${INTERNAL_IP}:8080/health}"

log_history() {
  local result="$1"
  printf '%s %s %s %s\n' "$(date -Iseconds)" "$image" "$result" "${BUILD_USER:-manual}" >> "$HISTORY_LOG"
}

# c. Lấy secret từ Secret Manager ghi vào /run/unibite/app.env (mode 0600)
# Nối bằng && vì subshell đứng trước || sẽ tắt set -e bên trong nó
if [[ "$SKIP_SECRET_FETCH" != "1" ]]; then
  if [[ -z "$SECRET_NAME" ]]; then
    echo "Error: SECRET_NAME is required when SKIP_SECRET_FETCH != 1" >&2
    exit 2
  fi
  (
    umask 077 &&
    mkdir -p /run/unibite &&
    gcloud secrets versions access latest --secret="$SECRET_NAME" > /run/unibite/app.env.tmp &&
    chmod 0600 /run/unibite/app.env.tmp &&
    mv /run/unibite/app.env.tmp /run/unibite/app.env
  ) || { rm -f /run/unibite/app.env.tmp; log_history "secret_failed"; exit 1; }
fi

# d. Pull image mới; nếu lỗi thì log pull_failed và exit 1, không đụng vào gì khác
if ! docker pull "$image"; then
  log_history "pull_failed"
  exit 1
fi

# e. Hàm release <image>: ghi .env, chạy compose up --no-deps app, poll /health khớp tag
release() {
  local img="$1"
  local tag="${img##*:}"

  cat > "$ENV_FILE" <<EOF || return 1
APP_IMAGE=${img}
APP_VERSION=${tag}
INTERNAL_IP=${INTERNAL_IP}
EOF

  docker compose --project-directory "$UNIBITE_DIR" up -d --no-deps app || return 1

  local deadline=$(( $(date +%s) + HEALTH_TIMEOUT ))
  local body
  while true; do
    body="$(curl -fsS -m 2 "$HEALTH_URL" 2>/dev/null || true)"
    if [[ "$body" == *"\"version\":\"${tag}\""* ]]; then
      return 0
    fi
    if (( $(date +%s) >= deadline )); then
      return 1
    fi
    sleep 1
  done
}

# f. Gọi release với image mới và xử lý tự rollback khi thất bại
if release "$image"; then
  if [[ -n "$current" ]]; then
    printf '%s\n' "$current" > "$PREV_FILE"
  fi
  log_history "success"
  exit 0
fi

# Thất bại, không có current để quay lui
if [[ -z "$current" ]]; then
  log_history "failed"
  exit 2
fi

# Thất bại, có current -> tự rollback về current (chỉ ghi 1 dòng log cho lần chạy này)
if release "$current"; then
  log_history "rolled_back"
  exit 1
else
  log_history "rollback_failed"
  exit 2
fi