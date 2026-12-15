# 🍔 UniBite: Food Ordering Platform for VNU Students

<p align="center">
  <img src="./fe/assets/images/unibite-icon.png" alt="UniBite Logo" width="110"/>
</p>

<p align="center">
  <b>Mobile food ordering for students and campus shops, backed by an API that is built, scanned, deployed,
  monitored and rolled back entirely as code on Google Cloud.</b>
</p>

<p align="center">
  <img src="https://img.shields.io/badge/Jenkins-CI%2FCD-D24939?style=for-the-badge&logo=jenkins&logoColor=white" alt="Jenkins"/>
  <img src="https://img.shields.io/badge/Terraform-IaC-7B42BC?style=for-the-badge&logo=terraform&logoColor=white" alt="Terraform"/>
  <img src="https://img.shields.io/badge/Ansible-Config-EE0000?style=for-the-badge&logo=ansible&logoColor=white" alt="Ansible"/>
  <img src="https://img.shields.io/badge/Google%20Cloud-Compute%20Engine-4285F4?style=for-the-badge&logo=googlecloud&logoColor=white" alt="GCP"/>
  <img src="https://img.shields.io/badge/Docker-Compose-2496ED?style=for-the-badge&logo=docker&logoColor=white" alt="Docker"/>
  <img src="https://img.shields.io/badge/SonarQube-Quality%20Gate-4E9BCD?style=for-the-badge&logo=sonarqube&logoColor=white" alt="SonarQube"/>
  <img src="https://img.shields.io/badge/Trivy-CVE%20Scan-1904DA?style=for-the-badge&logo=aqua&logoColor=white" alt="Trivy"/>
  <img src="https://img.shields.io/badge/Prometheus-Grafana-E6522C?style=for-the-badge&logo=prometheus&logoColor=white" alt="Prometheus"/>
</p>

---

## 📖 Contents
- [Architecture](#-architecture)
- [Delivery pipeline](#-delivery-pipeline)
- [Deploy, rollback and failure handling](#-deploy-rollback-and-failure-handling)
- [Security](#-security)
- [Observability](#-observability)
- [Data migration and staging data](#-data-migration-and-staging-data)
- [Failure drills](#-failure-drills)
- [Repository layout](#-repository-layout)
- [The application](#-the-application)
- [Run locally](#-run-locally)

---

## 🏗 Architecture

![UniBite architecture](docs/devops/architecture.png)

<sub>Source: [docs/devops/architecture.drawio](docs/devops/architecture.drawio) (open with draw.io / diagrams.net).</sub>

| VM (`asia-southeast1`) | Role | Public |
|---|---|---|
| `unibite-ci` | Jenkins, SonarQube + Postgres, Prometheus, Alertmanager, Grafana, blackbox exporter | nothing (UIs via IAP tunnel) |
| `unibite-staging` | nginx (TLS), app, Redis, Elasticsearch, node_exporter | 80/443 |
| `unibite-prod` | same stack, separate secrets and database | 80/443 |

- **Everything is code.**
  - [`infra/terraform`](infra/terraform) creates the VPC, firewall, 3 VMs, per-VM service accounts, Artifact
    Registry, Secret Manager secrets and a billing budget. State lives in a versioned GCS bucket.
  - [`infra/ansible`](infra/ansible) configures the VMs with 6 roles: `common` (users, SSH hardening, swap),
    `docker`, `node_exporter`, `app_stack`, `ci_stack`, `monitoring`. The second run reports `changed=0` on every
    host.
- **Network.** Only 80/443 are open to the internet. SSH goes through Identity-Aware Proxy. Only the CI VM may reach
  the app VMs (22/8080/9100).
- **Data.** MongoDB Atlas, with one database and one least-privileged user per environment
  (`unibite_staging` / `unibite_prod`). Elasticsearch is reached with an API key limited to the `foods` index.

## 🚢 Delivery pipeline

Jenkins multibranch pipeline: [`Jenkinsfile`](Jenkinsfile). One image per commit (`backend:<git sha>`, immutable tags)
is built once and promoted unchanged from staging to prod.

| Stage | Runs on | Blocks the release when |
|---|---|---|
| Gitleaks | every branch | a secret exists anywhere in the commit's history |
| Test (`node:test`, coverage → lcov) | every branch | a test fails |
| SonarQube + Quality Gate | `main` | the gate fails (new issues on new code) |
| Trivy fs | every branch | HIGH/CRITICAL CVE with a fix in the lockfile, or Dockerfile misconfiguration |
| Build → Trivy image | every branch | HIGH/CRITICAL CVE with a fix in the built image (scanned from `docker save`, no Docker socket) |
| Push → Artifact Registry | `main` | — |
| Deploy staging → smoke test | `main` | `/health` does not report the new SHA, or a data endpoint fails |
| **Manual approval** (no executor held, 1-day timeout) | `main` | — |
| Deploy prod → smoke test | `main` | same checks as staging |

- Every outcome goes to Discord: failed stage, staging ready for approval, prod deployed, auto-rollback.
- Measured: push to a healthy staging deploy in **≈2.5 minutes**.

## 🔁 Deploy, rollback and failure handling

[`deploy.sh`](infra/ansible/roles/app_stack/files/deploy.sh) runs on the app VM (Jenkins calls it over SSH):

1. Fetch the environment's secrets from Secret Manager into tmpfs. They are never written to disk or put in the
   image.
2. Pull the image. If the pull fails, nothing is touched.
3. Start the new container and wait until `/health` reports **the new commit SHA**. An HTTP 200 alone is not enough:
   an old container can answer 200.
4. If that does not happen within 60 s, redeploy the image that was running before and exit `1`. Jenkins posts
   `AUTO-ROLLBACK`. Exit `2` means the rollback also failed and a human must step in.

- `state/previous` is updated only after a **healthy** deploy, so a rollback always targets a known-good release.
- `flock` prevents a pipeline deploy and a manual rollback from interleaving.
- Covered by a 23-assertion test against a throwaway local registry
  ([`test_deploy.sh`](infra/ansible/roles/app_stack/tests/test_deploy.sh)).
- **One-click rollback:** Jenkins job [`Jenkinsfile.rollback`](Jenkinsfile.rollback) (`ENV` + optional SHA)
  verifies the live version afterwards and reports to Discord.

## 🔐 Security

- **Secrets:**
  - Never in git, Terraform state or images.
  - Each VM's service account can read **only its own** environment's secret.
  - Images are pulled with the VM identity, so there are no registry passwords.
- **Containers:**
  - Non-root (uid 1001), read-only root filesystem, `cap_drop: ALL`, `no-new-privileges`, memory limits.
  - npm/npx/corepack removed from the runtime image.
  - Redis and Elasticsearch are never published; the app port binds to the internal IP only.
- **Edge:**
  - Let's Encrypt TLS with HSTS.
  - `/metrics` returns 404 publicly; Prometheus scrapes it on the private network.
- **Leaked-secret history:** a VNPay secret had been committed in the past. It was rotated; the old finding is
  baselined by fingerprint, and the pipeline scans full history on every build.
- **CVE exceptions** in [`be/.trivyignore`](be/.trivyignore) carry a reason, a compensating control and an expiry
  date. When an entry expires the pipeline turns red, which forces a re-review.

## 📈 Observability

- **Metrics and probes:**
  - App RED metrics (`http_request_duration_seconds`, labelled by route *template* to keep cardinality bounded).
  - node_exporter on every VM.
  - Blackbox HTTPS probes of both public endpoints (TLS + body check).
- **Alerting:**
  - 6 Prometheus rules, unit-tested with `promtool test rules`: TargetDown, EndpointDown, HighErrorRate,
    HighLatencyP95, DiskAlmostFull, HighMemory.
  - Alertmanager groups by `alertname, env`, inhibits error-rate alerts while the endpoint is down, and posts to
    Discord.
- **Dashboards:** Grafana datasource and dashboards (node, UniBite RED) are provisioned from files.
- **Errors:** Sentry on backend and mobile app, release = commit SHA.

## 🗄 Data migration and staging data

- Production MongoDB was copied to the new cluster with matching document counts in all 9 collections. The restore
  refuses to run against a non-empty prod database.
- **Staging never holds real personal data.**
  - [`anonymize-staging.js`](infra/scripts/anonymize-staging.js) rewrites names, usernames, phones, avatars,
    passwords, addresses and free-text order notes. It runs in a throwaway local container, *before* upload.
  - It self-checks against the original and fails on any leak.
  - Tested on 29 cases with production-identical unique indexes
    ([`test-anonymize.sh`](infra/scripts/test-anonymize.sh)).

## 🧪 Failure drills

Run on 2026-12-15 against the real pipeline and staging. Write-up with timeline:
[postmortem](docs/devops/postmortem-2026-12-15-silent-500.md).

| Drill | Result |
|---|---|
| Fake API key committed on a branch | Blocked at **Gitleaks** |
| Outdated runtime base image | Blocked at **Trivy image**: 27 HIGH/CRITICAL CVEs, nothing pushed |
| Hard-coded password + `eval` + bug on `main` | Blocked at **Quality Gate** (3 new issues), no deploy |
| Release that crashes on start | **Auto-rollback** on staging after 68 s, Discord notified, old version kept serving |
| Endpoint returning 500 while health checks stay green | Passed every check, stopped at the prod approval; **HighErrorRate** fired 92 s after errors began; one-click rollback in 12 s |

## 📁 Repository layout

```
be/                     Node.js / Express API, Dockerfile, tests (node:test), sonar-project.properties
fe/                     Expo / React Native app (preview builds → staging, production builds → prod)
infra/terraform/        GCP: network, VMs, IAM, registry, secrets, budget
infra/ansible/          roles: common, docker, node_exporter, app_stack, ci_stack, monitoring
infra/scripts/          MongoDB migration + staging anonymization (with tests)
Jenkinsfile             CI/CD pipeline
Jenkinsfile.rollback    one-click rollback job
docs/devops/            architecture diagram, runbook, postmortem
```

Operations (bootstrap, deploy, rollback, secret rotation, alert first response):
[docs/devops/runbook.md](docs/devops/runbook.md).

---

## 📱 The application

**Customers:**
- JWT login with refresh-token rotation.
- Elasticsearch-powered search and filters, maps and GPS addresses, cart and vouchers.
- COD or **VNPay** payments, with IPN signature verification.
- Order tracking, reviews.

**Shops:**
- Store profile.
- Menu management with Cloudinary image upload.
- Order processing.
- Review insights.

**Backend:**
- Redis-backed idempotency keys on payment and order creation (no double charges on retries).
- Redis caching.
- Swagger UI at `/api-docs`.

| Layer | Stack |
|---|---|
| Mobile | React Native 0.81, Expo SDK 54 (Expo Router), TypeScript, Redux Toolkit, Sentry |
| API | Node.js 24, Express (ESM), Mongoose, Redis, Elasticsearch, VNPay, Cloudinary, JWT, Sentry, prom-client |
| Data | MongoDB Atlas, Redis 7, Elasticsearch 8 |

## 💻 Run locally

Requirements: Node.js 24, pnpm (via `corepack enable`), MongoDB, Redis; Elasticsearch is optional.

```bash
cd be
corepack pnpm install
corepack pnpm test            # unit tests + coverage
corepack pnpm dev             # http://localhost:8080, Swagger at /api-docs
```

**Backend environment variables** (`be/.env`):
- **Required:** `PORT`, `NODE_ENV`, `DATABASE_URL` (include the database name), `REDIS_URL`, `ELASTICSEARCH_URL`,
  `ELASTIC_API_KEY`, `JWT_ACCESS_SECRET`, `JWT_REFRESH_SECRET`.
- **Integrations:** `CLOUDINARY_*`, `VNP_TMNCODE`, `VNP_HASHSECRET`, `VNP_URL`, `VNP_RETURNURL`, `SENTRY_DSN`,
  `FRONTEND_URL`.

```bash
cd fe
npm install
npx expo start                # EXPO_PUBLIC_API_URL overrides the API base URL
```

---

<p align="center">Made by the <b>10h37 Team</b> · DevOps and infrastructure by <a href="https://github.com/Vuxchan">Lu Chan Vu</a></p>
