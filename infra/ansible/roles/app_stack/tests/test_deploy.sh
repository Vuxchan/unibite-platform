#!/usr/bin/env bash
# Local contract test for deploy.sh / rollback.sh. Needs only Docker.
# Fake "app" images are served from a throwaway local registry so `docker pull` is real:
#   good1/good2 = http-echo answering {"status":"OK","version":"goodN"} on :8080
#   (http-echo reserves /health for itself, so the fake app health path is /app-health)
#   bad         = busybox running `false` (never becomes healthy)
#   good3       = never pushed (pull must fail)
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
DEPLOY="$HERE/../files/deploy.sh"
ROLLBACK="$HERE/../files/rollback.sh"
REG=localhost:15000
IMG="$REG/unibite-test/app"
WORK="$(mktemp -d)"
A="$WORK/a"   # normal lifecycle
B="$WORK/b"   # never successfully deployed
PASS=0 FAIL=0

ok()   { PASS=$((PASS+1)); echo "  ok   - $1"; }
bad()  { FAIL=$((FAIL+1)); echo "  FAIL - $1"; }
check(){ if eval "$2"; then ok "$1"; else bad "$1  [$2]"; fi; }

cleanup() {
  for d in "$A" "$B"; do [ -f "$d/compose.yml" ] && docker compose --project-directory "$d" down -t 1 >/dev/null 2>&1; done
  docker rm -f unibite-test-registry >/dev/null 2>&1
  rm -rf "$WORK"
}
trap cleanup EXIT

echo "# setup: local registry + fake images"
docker run -d --rm --name unibite-test-registry -p 127.0.0.1:15000:5000 registry:2 >/dev/null || exit 1
for i in $(seq 30); do curl -sf "http://$REG/v2/" >/dev/null && break; sleep 0.5; done
for v in good1 good2; do
  printf 'FROM hashicorp/http-echo:1.0\nCMD ["-listen=:8080","-text={\\"status\\":\\"OK\\",\\"version\\":\\"%s\\"}"]\n' "$v" \
    | docker build -q -t "$IMG:$v" - >/dev/null
done
printf 'FROM busybox:1.37\nCMD ["false"]\n' | docker build -q -t "$IMG:bad" - >/dev/null
for v in good1 good2 bad; do docker push -q "$IMG:$v" >/dev/null || exit 1; done

# Each UNIBITE_DIR mimics what Ansible leaves on the VM: compose.yml + .env holding only INTERNAL_IP.
mkproject() { # dir port
  mkdir -p "$1/state"
  cat > "$1/compose.yml" <<EOF
services:
  app:
    image: \${APP_IMAGE}
    environment:
      APP_VERSION: \${APP_VERSION}
    ports: ["\${INTERNAL_IP}:$2:8080"]
    restart: unless-stopped
EOF
  echo "INTERNAL_IP=127.0.0.1" > "$1/.env"
}
mkproject "$A" 18080
mkproject "$B" 18081

export SKIP_SECRET_FETCH=1 HEALTH_TIMEOUT=10
runA() { UNIBITE_DIR="$A" HEALTH_URL=http://127.0.0.1:18080/app-health "$@"; }
runB() { UNIBITE_DIR="$B" HEALTH_URL=http://127.0.0.1:18081/app-health "$@"; }
serving() { curl -s -m 2 http://127.0.0.1:18080/app-health; }
prev()    { cat "$A/state/previous" 2>/dev/null; }

echo "# 1. first deploy good1"
runA bash "$DEPLOY" "$IMG:good1"; rc=$?
check "exit 0" "[ $rc -eq 0 ]"
check ".env has APP_VERSION=good1" "grep -qx 'APP_VERSION=good1' '$A/.env'"
check ".env keeps INTERNAL_IP" "grep -qx 'INTERNAL_IP=127.0.0.1' '$A/.env'"
check "serving good1" "serving | grep -q '\"version\":\"good1\"'"

echo "# 2. deploy good2"
runA bash "$DEPLOY" "$IMG:good2"; rc=$?
check "exit 0" "[ $rc -eq 0 ]"
check "previous = good1" "[ \"\$(prev)\" = '$IMG:good1' ]"
check "serving good2" "serving | grep -q '\"version\":\"good2\"'"

echo "# 3. deploy broken image -> auto rollback"
runA bash "$DEPLOY" "$IMG:bad"; rc=$?
check "exit 1 (rolled back)" "[ $rc -eq 1 ]"
check "serving good2 again" "serving | grep -q '\"version\":\"good2\"'"
check ".env back to good2" "grep -qx 'APP_IMAGE=$IMG:good2' '$A/.env'"
check "previous still good1 (failed deploy is not a release)" "[ \"\$(prev)\" = '$IMG:good1' ]"

echo "# 4. deploy image that does not exist -> nothing touched"
runA bash "$DEPLOY" "$IMG:good3"; rc=$?
check "exit 1" "[ $rc -eq 1 ]"
check "serving good2" "serving | grep -q '\"version\":\"good2\"'"
check "previous unchanged" "[ \"\$(prev)\" = '$IMG:good1' ]"
check ".env unchanged" "grep -qx 'APP_IMAGE=$IMG:good2' '$A/.env'"

echo "# 5. rollback.sh without argument -> previous release"
runA bash "$ROLLBACK"; rc=$?
check "exit 0" "[ $rc -eq 0 ]"
check "serving good1" "serving | grep -q '\"version\":\"good1\"'"
check "previous = good2 (rollback is itself a release)" "[ \"\$(prev)\" = '$IMG:good2' ]"

echo "# 6. never-deployed dir + broken image -> exit 2"
runB bash "$DEPLOY" "$IMG:bad"; rc=$?
check "exit 2" "[ $rc -eq 2 ]"

echo "# 7. rollback.sh with no previous -> exit 2, no hang"
runB timeout 20 bash "$ROLLBACK"; rc=$?
check "exit 2" "[ $rc -eq 2 ]"

echo "# 8. history.log: one line per deploy.sh run: <ISO-time> <image> <result> <user>"
LINE_RE="^[0-9]{4}-[0-9]{2}-[0-9]{2}T[^ ]+ $REG/unibite-test/app:[a-z0-9]+ [a-z_]+ manual$"
check "A has 5 lines" "[ \$(wc -l < '$A/state/history.log') -eq 5 ]"
check "B has 1 line" "[ \$(wc -l < '$B/state/history.log') -eq 1 ]"
check "all lines well-formed" "[ -s '$A/state/history.log' ] && ! grep -Evh '$LINE_RE' '$A/state/history.log' '$B/state/history.log' | grep -q ."

echo "# $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
