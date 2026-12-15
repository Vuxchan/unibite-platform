#!/usr/bin/env bash
# One-shot migration: old Atlas -> new Atlas (GCP).
#   prod    = exact copy of OLD_DB into unibite_prod (refuses to run if unibite_prod is not empty)
#   staging = anonymized copy (done in a throwaway local mongo; real PII never reaches staging)
# All tools run inside mongo:7. URIs travel as env vars, never as argv (argv shows up in `ps`).
#
# Required env: OLD_URI OLD_DB NEW_PROD_URI NEW_STAGING_URI STAGING_PASSWORD_HASH
set -euo pipefail

: "${OLD_URI:?required}" "${OLD_DB:?required}" "${NEW_PROD_URI:?required}"
: "${NEW_STAGING_URI:?required}" "${STAGING_PASSWORD_HASH:?required}"
export OLD_URI OLD_DB NEW_PROD_URI NEW_STAGING_URI STAGING_PASSWORD_HASH

HERE="$(cd "$(dirname "$0")" && pwd)"
NAME="unibite-migrate-$$"
WORK="$(mktemp -d)"   # raw dumps contain real PII: deleted on every exit path
cleanup() { docker rm -f "$NAME" >/dev/null 2>&1 || true; rm -rf "$WORK"; }
trap cleanup EXIT

docker run -d --rm --name "$NAME" -v "$WORK:/dump" -v "$HERE:/scripts:ro" mongo:7 >/dev/null
for _ in $(seq 60); do
  docker exec "$NAME" mongosh --quiet --eval 'db.runCommand({ping:1}).ok' >/dev/null 2>&1 && break; sleep 1
done

# Run a shell snippet inside the tools container with the URIs available as env vars.
x() { docker exec -e OLD_URI -e OLD_DB -e NEW_PROD_URI -e NEW_STAGING_URI -e STAGING_PASSWORD_HASH "$NAME" sh -c "$1"; }

echo "== guard: unibite_prod must be empty (never overwrite live prod data)"
x 'mongosh --quiet "$NEW_PROD_URI" --eval "
  const n = db.getSiblingDB(\"unibite_prod\").getCollectionNames().length;
  if (n) { print(\"unibite_prod already has \" + n + \" collections, aborting\"); quit(1); }"'

echo "== dump old"
x 'mongodump --quiet --uri "$OLD_URI" --db "$OLD_DB" --archive=/dump/old.archive --gzip'

echo "== restore -> new prod (unibite_prod)"
x 'mongorestore --quiet --uri "$NEW_PROD_URI" --archive=/dump/old.archive --gzip \
     --nsFrom "$OLD_DB.*" --nsTo "unibite_prod.*"'

echo "== local: restore orig + unibite_staging, anonymize"
x 'mongorestore --quiet --archive=/dump/old.archive --gzip --nsFrom "$OLD_DB.*" --nsTo "orig.*"'
x 'mongorestore --quiet --archive=/dump/old.archive --gzip --nsFrom "$OLD_DB.*" --nsTo "unibite_staging.*"'
x 'mongosh --quiet mongodb://localhost/unibite_staging --file /scripts/anonymize-staging.js'

echo "== restore anonymized -> new staging (unibite_staging, --drop: staging is disposable)"
x 'mongodump --quiet --db unibite_staging --archive=/dump/staging.archive --gzip'
x 'mongorestore --quiet --uri "$NEW_STAGING_URI" --archive=/dump/staging.archive --gzip --drop \
     --nsInclude "unibite_staging.*"'

echo "== verify document counts"
x 'mongosh --quiet --nodb --eval "
  const count = (uri, name) => {
    const d = connect(uri).getSiblingDB(name), r = {};
    d.getCollectionNames().filter(c => !c.startsWith(\"system.\")).forEach(c => r[c] = d[c].countDocuments());
    return r;
  };
  const old = count(process.env.OLD_URI, process.env.OLD_DB);
  const prod = count(process.env.NEW_PROD_URI, \"unibite_prod\");
  const stg = count(process.env.NEW_STAGING_URI, \"unibite_staging\");
  let bad = 0;
  print(\"collection\".padEnd(16) + \"old\".padStart(8) + \"prod\".padStart(8) + \"staging\".padStart(9));
  for (const c of Object.keys(old).sort()) {
    const ok = old[c] === prod[c] && old[c] === stg[c];
    if (!ok) bad++;
    print(c.padEnd(16) + String(old[c]).padStart(8) + String(prod[c]).padStart(8) + String(stg[c]).padStart(9) + (ok ? \"\" : \"   MISMATCH\"));
  }
  quit(bad ? 1 : 0);"'

echo "== done; raw dumps removed on exit"
