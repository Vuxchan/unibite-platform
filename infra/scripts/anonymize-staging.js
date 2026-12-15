// Run with mongosh against the target staging DB (e.g., mongosh "$STAGING_URI" anonymize-staging.js)
// Fail closed: abort immediately if STAGING_PASSWORD_HASH is missing to avoid overwriting passwords with an empty value.
const HASH = process.env.STAGING_PASSWORD_HASH;
if (!HASH || !HASH.trim()) {
  print("ERROR: STAGING_PASSWORD_HASH environment variable is required.");
  quit(1);
}

const phoneUserIds = [];
const userOps = [];
let n = 0;

db.users
  .find()
  .sort({ _id: 1 })
  .forEach((u) => {
    n += 1;

    const idHex =
      typeof u._id.toHexString === "function"
        ? u._id.toHexString()
        : String(u._id);

    const setFields = {
      name: `User ${n}`,
      username: `user_${idHex}`,
      password: HASH,
      avatar: null,
    };

    // Only assign a fake phone number if the user already has one; do not add the field when missing.
    if (u.phone != null && u.phone !== "") {
      phoneUserIds.push(u._id);
      setFields.phone = "09" + String(n).padStart(8, "0");
    }

    if (Array.isArray(u.addresses)) {
      setFields.addresses = u.addresses.map((a, idx) => ({
        ...a,
        address: `Staging address ${idx + 1}`,
        latitude: null,
        longitude: null,
        // Scrub address title (may contain personal names) by replacing it with type if present.
        ...(a.title != null ? { title: a.type ?? null } : {}),
      }));
    }

    userOps.push({
      updateOne: {
        filter: { _id: u._id },
        update: { $set: setFields },
      },
    });
  });

// Phase 1: assign a unique temporary phone ("tmp_<_id>") before bulk-writing fake numbers
// to avoid E11000 duplicate key errors on the unique phone index (both against un-updated real
// numbers and against duplicate unset/null entries on a non-sparse unique index).
// - Uses an aggregation pipeline update ([...]) to reference each document's own $_id.
// - "tmp_<_id>" is unique per document and cannot collide with real or fake numeric phones.
// - Phone regex validation is enforced by Mongoose, not MongoDB, so this temporary value is allowed.
if (phoneUserIds.length > 0) {
  db.users.updateMany(
    { _id: { $in: phoneUserIds } },
    [{ $set: { phone: { $concat: ["tmp_", { $toString: "$_id" }] } } }]
  );
}

if (userOps.length > 0) {
  db.users.bulkWrite(userOps);
}

// Anonymize PII fields on orders, skipping documents where the field is missing or null.
db.orders.updateMany(
  { phone: { $exists: true, $ne: null } },
  { $set: { phone: "0900000000" } }
);
db.orders.updateMany(
  { deliveryAddress: { $exists: true, $ne: null } },
  { $set: { deliveryAddress: "Staging address" } }
);
db.orders.updateMany(
  { note: { $exists: true, $ne: null } },
  { $set: { note: "Staging note" } }
);

// Self-check against the "orig" database on the same server.
const o = db.getSiblingDB("orig");

const origUsers = new Map();
o.users.find().forEach((u) => {
  origUsers.set(String(u._id), u);
});

let leakedUsers = 0;
db.users.find().forEach((u) => {
  const orig = origUsers.get(String(u._id));
  if (!orig) return;

  const sameName = orig.name != null && u.name === orig.name;
  const sameUsername = orig.username != null && u.username === orig.username;
  const samePhone =
    orig.phone != null && orig.phone !== "" && u.phone === orig.phone;

  if (sameName || sameUsername || samePhone) {
    leakedUsers += 1;
  }
});

// Use $elemMatch to catch users with multiple addresses where only one still retains coordinates.
const leakedCoords = db.users.countDocuments({
  addresses: {
    $elemMatch: {
      $or: [
        { latitude: { $exists: true, $ne: null } },
        { longitude: { $exists: true, $ne: null } },
      ],
    },
  },
});

const origOrders = new Map();
o.orders.find().forEach((ord) => {
  origOrders.set(String(ord._id), ord);
});

let leakedOrders = 0;
db.orders.find().forEach((ord) => {
  const orig = origOrders.get(String(ord._id));
  if (!orig) return;

  const samePhone =
    orig.phone != null && orig.phone !== "" && ord.phone === orig.phone;
  const sameAddress =
    orig.deliveryAddress != null &&
    orig.deliveryAddress !== "" &&
    ord.deliveryAddress === orig.deliveryAddress;
  const sameNote =
    orig.note != null && orig.note !== "" && ord.note === orig.note;

  if (samePhone || sameAddress || sameNote) {
    leakedOrders += 1;
  }
});

const totalLeaks = leakedUsers + leakedCoords + leakedOrders;
print(
  `Self-check: leakedUsers=${leakedUsers}, leakedCoords=${leakedCoords}, leakedOrders=${leakedOrders}`
);

if (totalLeaks !== 0) {
  print(`ERROR: Self-check failed (${totalLeaks} leak(s) detected).`);
  quit(1);
}

print(`Anonymization complete: ${userOps.length} user(s) processed.`);