#!/usr/bin/env bash
# Contract test for anonymize-staging.js: load the fixture into `orig` and `unibite_staging`
# on a throwaway mongo:7, anonymize `unibite_staging`, then compare against `orig`.
set -uo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
NAME="unibite-anon-test-$$"
export STAGING_PASSWORD_HASH='$2b$10$stagingstagingstagingsOSTAGINGHASHSTAGINGHASHSTAGIN'

cleanup() { docker rm -f "$NAME" >/dev/null 2>&1; }
trap cleanup EXIT

docker run -d --rm --name "$NAME" -v "$HERE:/scripts:ro" mongo:7 >/dev/null || exit 1
for i in $(seq 60); do docker exec "$NAME" mongosh --quiet --eval 'db.runCommand({ping:1}).ok' >/dev/null 2>&1 && break; sleep 1; done

msh() { docker exec -e STAGING_PASSWORD_HASH "$NAME" mongosh --quiet "$@"; }

echo "# load fixture into orig + unibite_staging"
msh --eval '
  const f = EJSON.parse(require("fs").readFileSync("/scripts/fixtures/anonymize-fixture.json", "utf8"));
  for (const dbName of ["orig", "unibite_staging"]) {
    const d = db.getSiblingDB(dbName);
    for (const [coll, docs] of Object.entries(f)) d[coll].insertMany(docs);
    // Same unique indexes as the real users collection (mongoose `unique: true`, NOT sparse:
    // a missing phone counts as null, so at most one user may lack a phone at any moment).
    d.users.createIndex({ phone: 1 }, { unique: true });
    d.users.createIndex({ username: 1 }, { unique: true });
  }' >/dev/null || exit 1

echo "# run anonymize-staging.js on unibite_staging"
msh mongodb://localhost/unibite_staging --file /scripts/anonymize-staging.js; rc=$?

echo "# assertions"
msh --eval '
  const o = db.getSiblingDB("orig"), s = db.getSiblingDB("unibite_staging");
  const HASH = process.env.STAGING_PASSWORD_HASH;
  let pass = 0, fail = 0;
  const check = (name, cond) => { if (cond) { pass++; print("  ok   - " + name); } else { fail++; print("  FAIL - " + name); } };

  const oUsers = o.users.find().toArray(), sUsers = s.users.find().toArray();
  const byId = new Map(oUsers.map(u => [String(u._id), u]));
  const oOrders = o.orders.find().toArray(), sOrders = s.orders.find().toArray();
  const oOrderById = new Map(oOrders.map(x => [String(x._id), x]));
  const realPhones = new Set([...oUsers, ...oOrders].map(x => x.phone).filter(Boolean));

  for (const c of ["users", "orders", "comments"])
    check(c + " count equal", o[c].countDocuments() === s[c].countDocuments());
  check("user _ids preserved", sUsers.every(u => byId.has(String(u._id))));
  check("order _ids preserved", sOrders.every(x => oOrderById.has(String(x._id))));

  check("no user keeps real name", sUsers.every(u => u.name !== byId.get(String(u._id)).name));
  check("no user keeps real username", sUsers.every(u => u.username !== byId.get(String(u._id)).username));
  check("no real phone in users", sUsers.every(u => !realPhones.has(u.phone)));
  check("user without phone still has none", !("phone" in s.users.findOne({ _id: ObjectId("65a000000000000000000002") })));
  check("fake phones are unique", new Set(sUsers.map(u => u.phone).filter(Boolean)).size === sUsers.filter(u => u.phone).length);
  check("fake phones match 09 + 8 digits", sUsers.every(u => !u.phone || /^09\d{8}$/.test(u.phone)));
  check("no avatar left", sUsers.every(u => u.avatar == null));
  check("every password is the staging hash", sUsers.every(u => u.password === HASH));
  check("admin is still admin", s.users.findOne({ _id: ObjectId("65a000000000000000000002") }).role === "admin");
  check("roles unchanged", sUsers.every(u => u.role === byId.get(String(u._id)).role));

  const addrs = sUsers.flatMap(u => u.addresses || []);
  const oAddrs = new Map(oUsers.flatMap(u => u.addresses || []).map(a => [a._id, a]));
  check("addresses count preserved", addrs.length === oAddrs.size);
  check("no address has coordinates", addrs.every(a => a.latitude == null && a.longitude == null));
  check("no real address text", addrs.every(a => a.address !== oAddrs.get(a._id)?.address));
  check("address _id/type/isDefault kept", addrs.every(a => oAddrs.has(a._id) && a.type === oAddrs.get(a._id).type && a.isDefault === oAddrs.get(a._id).isDefault));
  check("defaultDeliveryAddressId points to an existing address",
    sUsers.filter(u => u.defaultDeliveryAddressId).every(u => (u.addresses || []).some(a => a._id === u.defaultDeliveryAddressId)));
  check("addresses:null user did not crash and stays null", s.users.findOne({ _id: ObjectId("65a000000000000000000003") }).addresses === null);

  check("no real phone in orders", sOrders.every(x => !realPhones.has(x.phone)));
  check("no real deliveryAddress in orders", sOrders.every(x => x.deliveryAddress !== oOrderById.get(String(x._id)).deliveryAddress));
  check("no real order note", sOrders.every(x => x.note == null || x.note !== oOrderById.get(String(x._id)).note));
  check("order without note still has none", !("note" in s.orders.findOne({ _id: ObjectId("65b000000000000000000002") })));
  check("statusHistory untouched", JSON.stringify(s.orders.findOne({ _id: ObjectId("65b000000000000000000001") }).statusHistory) === JSON.stringify(o.orders.findOne({ _id: ObjectId("65b000000000000000000001") }).statusHistory));
  check("order money/status untouched", sOrders.every(x => x.totalPrice === oOrderById.get(String(x._id)).totalPrice && x.status === oOrderById.get(String(x._id)).status));
  check("comments unchanged", JSON.stringify(o.comments.find().toArray()) === JSON.stringify(s.comments.find().toArray()));
  check("orig untouched", o.users.findOne({ _id: ObjectId("65a000000000000000000001") }).phone === "0912345678");

  print("# " + pass + " passed, " + fail + " failed");
  quit(fail === 0 ? 0 : 1);
'; arc=$?

echo "# anonymize exit code: $rc (expect 0)"
[ "$rc" -eq 0 ] && [ "$arc" -eq 0 ]
