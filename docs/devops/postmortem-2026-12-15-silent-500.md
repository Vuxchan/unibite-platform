# Postmortem: `GET /api/categories` returned 500 on staging while every check was green

- **Date:** 2026-12-15 (planned failure drill; staging only, prod never received the release)
- **Duration of user-facing errors:** 4 min 40 s (11:14:28 → 11:19:08 UTC) once traffic arrived; release live 10 min before that
- **Impact:** 236 of 689 requests failed (234 × 500, 2 × 502 during the rollback container swap). No data loss.
- **Status:** resolved by rolling staging back to the previous release

## Summary
Release `4c81893` changed the sort of the root-category query to an invalid value
(`.sort({ name: "alphabetical" })`). Mongoose rejects that while building the query, so every call to
`GET /api/categories` returned 500.

Every automated check before and during the deploy passed:
- unit tests;
- the SonarQube quality gate;
- `deploy.sh` (which waits for `/health` to report the new SHA);
- the pipeline smoke test (`/health` + `/api/foods`).

The failure was found by the `HighErrorRate` alert on real traffic, 1.5 minutes after requests started. Staging
was rolled back with the `unibite-rollback` job.

## Timeline (UTC)
| Time | Event | Source |
|---|---|---|
| 11:07:00 | Commit `4c81893` pushed to `main` | operator log |
| 11:09:07 | Deployed to staging: health check reports `4c81893` → **success**; smoke test green; Discord "prod is waiting for approval" | `history.log`, Jenkins `main#7` |
| 11:09 → 11:14 | Bug live on staging, **no traffic → no signal** (5xx ratio is 0/0 = no data) | Prometheus |
| — | Prod approval **aborted** by operator (drill rule: never promote) | Jenkins `main#7` ABORTED |
| 11:14:28 | Traffic starts (1 req/s on `/api/categories`); every request returns 500 | `drill4.log` |
| 11:15:00 | `HighErrorRate{env="staging"}` pending (ratio > 5 % over 5 min) | Prometheus `ALERTS` |
| 11:16:00 | Alert **firing** after `for: 1m` → Discord `[FIRING:1] HighErrorRate staging (critical)` | Prometheus, Discord |
| ~11:18:55 | Operator runs `unibite-rollback` (`ENV=staging`, `IMAGE_TAG` empty = previous release) | Jenkins `unibite-rollback#1` (12.3 s) |
| 11:19:05–07 | 2 × 502 while the app container is replaced | `drill4.log` |
| 11:19:07 | `e2f9270` healthy on staging; Discord "ROLLBACK staging: now serving e2f9270" | `history.log`, Discord |
| 11:19:08 | Requests return 200 again | `drill4.log` |
| 11:23:30 | Alert stops firing: the 5-minute rate window no longer contains enough errors | Prometheus |
| 11:26 | Discord `[RESOLVED]` (Alertmanager sends resolutions on its group interval) | Discord |

**Key intervals:**
- Time to detect, from the first failing request to the alert: **1 min 32 s**.
- Time to mitigate, from the alert to the rollback being healthy: **3 min 07 s**. Most of this was human reaction;
  the job itself took 12 s.
- Error budget spent: 4 min 40 s of failed requests.

## Root cause
An invalid argument to `Query.sort()` in `be/services/categoryService.js#getRoot`.

Contributing factors (why it reached an environment):
1. **No test covers `categoryService.getRoot`.** The suite tests payments, idempotency, metrics and health, not
   categories.
2. **The quality gate cannot see it.** A string sort value is valid JavaScript, and the type is only checked at
   runtime by Mongoose.
3. **The deploy gate checks liveness and version, not behaviour.** `/health` answered `OK` with the new SHA, which
   is exactly what `deploy.sh` waits for.
4. **The smoke test covers one data endpoint (`/api/foods`).** A smoke test only proves the paths it calls.

## Detection: why the alert worked and the checks did not
- `/health` answers *"is the process up and on the expected version?"*
- `HighErrorRate` answers *"are real requests succeeding?"*, from the RED metrics every request records:
  `sum by (env) (rate(5xx[5m])) / sum by (env) (rate(all[5m])) > 0.05` for 1 minute.

That second question is the one that mattered. The same class of failure happened for real during the migration,
when a connection string without a database name made every query fail while `/health` stayed `OK`.

**Gap shown by the drill:** the bug was live for 5 minutes with no traffic and therefore no alert. Zero traffic gives
0/0 = no data, which is deliberate (it prevents false alarms at night). But it means a low-traffic endpoint can stay
broken unnoticed.

## Resolution
`unibite-rollback` with `ENV=staging` and no tag:
- `rollback.sh` redeployed `state/previous` (`e2f9270`) through the same health-gated `deploy.sh`.
- The job then confirmed the live version and posted to Discord.

Prod was never affected, because the approval gate stopped the release.

## What went well
- The approval gate stopped the broken release from reaching prod while it was still green everywhere.
- The alert fired with clear labels (`env=staging`, `severity=critical`) and a link to the query.
- Rollback was one click and took 12 s. `previous` pointed at a known-good release, because only healthy deploys
  update it.

## What went badly
- Every pre-deploy check was green for a broken release.
- 2 × 502 during the container swap: deploys and rollbacks are not zero-downtime (single container, ~2 s gap).
- The `[RESOLVED]` notification arrived ~2.5 min after the alert stopped firing. This is not misleading, but it is
  slower than it looks.

## Action items
| # | Action | Type | Priority |
|---|---|---|---|
| 1 | Smoke test calls every public read endpoint (`/api/categories`, `/api/shops`, `/api/foods`) and checks for 2xx | prevent | high |
| 2 | Service tests for `categoryService` (sort/filter paths) against an in-memory MongoDB | prevent | high |
| 3 | Synthetic blackbox probe for one DB-backed endpoint per env, so failures are seen without user traffic | detect | medium |
| 4 | Automatic rollback when `HighErrorRate` fires within 15 min after a deploy (Alertmanager webhook → Jenkins rollback job) | mitigate | medium |
| 5 | Zero-downtime swap: start the new container next to the old one and switch nginx upstream after health passes | mitigate | low |

## Other drills run the same day
| Drill | Expected | Result |
|---|---|---|
| Fake API key committed on a branch | Pipeline red at **Gitleaks** | ✅ red at Gitleaks. The first run also failed `main` and `demo/trivy`, because gitleaks scanned all fetched branches (`--all`). Fixed to scan only history reachable from the built commit |
| Outdated runtime base image (`node:24.0.0-alpine`) | Red at **Trivy image** | ✅ 27 HIGH/CRITICAL (alpine 3.21.3), nothing pushed |
| Hard-coded password, `eval`, `NaN` comparison on `main` | Red at **Quality Gate**, no deploy | ✅ "New issues = 3, required 0"; Push/Deploy skipped |
| Release that crashes on start (missing env var) | Auto-rollback on staging | ✅ deploy at 11:03:06, `rolled_back` at 11:04:14 (**68 s**: 60 s health timeout + restore), staging kept serving `e2f9270`, Discord `AUTO-ROLLBACK` |
