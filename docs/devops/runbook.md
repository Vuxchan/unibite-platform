# UniBite operations runbook

Environments (GCP project `unibite-517515`, region `asia-southeast1`, zone `asia-southeast1-b`):

| VM | Internal IP | Public | Runs |
|---|---|---|---|
| `unibite-ci` | 10.10.0.10 | ephemeral, nothing listens publicly | Jenkins, SonarQube + Postgres, Prometheus, Alertmanager, Grafana, blackbox |
| `unibite-staging` | 10.10.0.20 | `https://api-staging.34-142-234-217.sslip.io` | nginx, app, Redis, Elasticsearch |
| `unibite-prod` | 10.10.0.30 | `https://api.34-124-173-27.sslip.io` | nginx, app, Redis, Elasticsearch |

Only TCP 80/443 are open to the internet. SSH is IAP-only. The `ci` VM may reach app VMs on 22/8080/9100.

---

## 0. Every shell session
```bash
export ANSIBLE_CONFIG=/mnt/d/momo_talent/unibite-platform/infra/ansible/ansible.cfg   # ansible ignores cfg in world-writable dirs (/mnt/d on WSL)
export ANSIBLE_REMOTE_USER=$(gcloud compute os-login describe-profile --format='value(posixAccounts[0].username)')
```

## 1. Access the internal UIs (IAP tunnel)
```bash
gcloud compute ssh unibite-ci --tunnel-through-iap --zone asia-southeast1-b -- -N \
  -L 8080:localhost:8080 -L 9000:localhost:9000 -L 3000:localhost:3000 -L 9090:localhost:9090 -L 9093:localhost:9093
```
Jenkins :8080 · SonarQube :9000 · Grafana :3000 (admin password: `infra/ansible/.secrets/grafana-admin`) ·
Prometheus :9090 · Alertmanager :9093.

## 2. Start / stop the VMs (cost)
```bash
gcloud compute instances stop  unibite-ci unibite-staging unibite-prod --zone asia-southeast1-b
gcloud compute instances start unibite-ci unibite-staging unibite-prod --zone asia-southeast1-b
```
Everything comes back by itself: swap via fstab; Docker, node_exporter and Jenkins via systemd; containers via
`restart: unless-stopped`; `/run/unibite` via tmpfiles.d.

After a stop, the app has no secrets until the next deploy, because `/run` is tmpfs. Re-deploy the current image
(section 6) or run the pipeline. The `ci` public IP changes; nothing depends on it.

---

## 3. Bootstrap from an empty GCP project
```bash
P=unibite-517515
gcloud services enable compute.googleapis.com artifactregistry.googleapis.com secretmanager.googleapis.com \
  iap.googleapis.com billingbudgets.googleapis.com cloudresourcemanager.googleapis.com iam.googleapis.com --project $P
gcloud storage buckets create gs://$P-tfstate --location asia-southeast1 --uniform-bucket-level-access --public-access-prevention
gcloud storage buckets update gs://$P-tfstate --versioning
gcloud auth application-default set-quota-project $P
cd infra/terraform && cp terraform.tfvars.example terraform.tfvars   # fill project_id, billing_account_id
terraform init && terraform plan -input=false -out=tfplan && terraform apply tfplan
terraform output -json > ../ansible/tf_outputs.json
```
`iam.googleapis.com` is required: the first apply stopped half-way without it. Re-plan after enabling it;
Terraform converges from the partial state.

## 4. Configure the VMs (Ansible)
```bash
cd infra/ansible
read -rsp "Discord webhook URL: " DISCORD_WEBHOOK_URL; echo; export DISCORD_WEBHOOK_URL
ansible-playbook site.yml --limit unibite-staging --tags base,app   # canary
ansible-playbook site.yml                                           # everything
ansible-playbook site.yml                                           # must report changed=0 everywhere
```
Play order matters: the `ci` play exports `jenkins_pubkey`, which `app_stack` installs for `deploy@app`.

Generated secrets live in `infra/ansible/.secrets/` (gitignored): ES passwords, Sonar DB, Grafana admin.

## 5. Secrets per environment (once, and on rotation)
1. **Elasticsearch API key** limited to the `foods` index (run against each app VM):
   ```bash
   gcloud compute ssh unibite-staging --tunnel-through-iap --zone asia-southeast1-b --command \
     'cd /opt/unibite && sudo docker compose exec -T elasticsearch sh -c "curl -s -u elastic:\$ELASTIC_PASSWORD -X POST localhost:9200/_security/api_key -H content-type:application/json -d @-"' <<'EOF'
   {"name":"unibite-app","role_descriptors":{"foods":{"indices":[{"names":["foods"],"privileges":["all"]}]}}}
   EOF
   ```
   Use the `encoded` field.
2. **Build the dotenv in a 0600 temp file and upload it:** `gcloud secrets versions add unibite-<env>-env --data-file=<file>`,
   then `shred -u <file>`.
   - Required keys: `NODE_ENV=production`, `PORT=8080`, `DATABASE_URL`, `REDIS_URL=redis://redis:6379`,
     `ELASTICSEARCH_URL=http://elasticsearch:9200`, `ELASTIC_API_KEY`, `JWT_ACCESS_SECRET`, `JWT_REFRESH_SECRET`
     (`openssl rand -hex 32`, **different per env**), `API_URL`, `VNP_RETURNURL=https://<fqdn>/api/payments/vnpay-return`,
     `SWAGGER_SPEC_PATH`, plus `CLOUDINARY_*`, `VNP_TMNCODE`, `VNP_HASHSECRET`, `VNP_URL`, `SENTRY_DSN`, `FRONTEND_URL`.
   - **`DATABASE_URL` must:**
     - use the non-SRV form `mongodb://host1,host2,host3/...`. This is the compensating control for the mongodb
       SRV CVE in `.trivyignore`.
     - **include the database name** after the hosts (`/unibite_prod` or `/unibite_staging`). Without it the
       driver uses `test`, and the narrowly scoped user gets "not allowed" (seen twice during setup).
   - The code reads `JWT_ACCESS_SECRET`/`JWT_REFRESH_SECRET`. If either is missing it falls back to a public
     `dev-*` default, so never leave them unset.
3. Disable stale versions: `gcloud secrets versions disable <n> --secret=unibite-<env>-env`.
4. **Rotate a secret** = add a new version, then redeploy (section 6). `deploy.sh` fetches `latest` on every
   deploy.

## 6. Deploy
- **Normal path:** merge to `main` of the fork. The pipeline deploys staging and posts to Discord, then waits for
  approval (Jenkins → build → *Deploy*), then deploys prod.
- **Manual (same command Jenkins runs):**
  ```bash
  IMG=asia-southeast1-docker.pkg.dev/unibite-517515/unibite/backend:<sha7>
  gcloud compute ssh unibite-staging --tunnel-through-iap --zone asia-southeast1-b \
    --command "sudo -H -u deploy /opt/unibite/deploy.sh $IMG; echo EXIT=\$?"
  ```
- **Exit codes:**
  - `0`: healthy.
  - `1`: new image unhealthy, previous image restored.
  - `2`: failed and not rolled back (first deploy or rollback also failed). Investigate immediately.
- History: `/opt/unibite/state/history.log` (`<time> <image> <result> <who>`). The last healthy release before the
  current one: `/opt/unibite/state/previous`.

## 7. Rollback
- **Jenkins job `unibite-rollback`:** `ENV` = staging|prod; `IMAGE_TAG` empty = previous release, or a 7-char SHA.
  The job verifies the live version afterwards and posts to Discord.
- **Manual:** `sudo -H -u deploy /opt/unibite/rollback.sh [image]`.
- **Limit:** there are no database migrations. Rolling back across a schema-incompatible change is unsafe;
  keep releases backward-compatible.

## 8. Jenkins / SonarQube one-time UI setup
1. Jenkins first start:
   - `sudo cat /var/lib/jenkins/secrets/initialAdminPassword`.
   - Install **no** plugins from the wizard (they are installed by Ansible from `plugins.txt`).
   - Create the admin user.
2. SonarQube (`admin`/`admin` → change):
   - Create a global analysis token.
   - Administration → General → *Allowed addresses* (`sonar.validateWebhooks.allowedAddresses`) = `172.17.0.1`.
     Allow only this address; keep validation on (it is SSRF protection).
   - Add webhook `http://host.docker.internal:8080/sonarqube-webhook/`.
3. Jenkins credentials:
   - `sonar-token` (secret text).
   - `discord-webhook` (secret text).
   - `github-read` (SSH key, user `git`): a **read-only deploy key** of the fork. Test the key before pasting it:
     `ssh -i key -o IdentitiesOnly=yes -T git@github.com` must greet the *repository*.
4. Manage Jenkins → System:
   - SonarQube server `sonarqube` = `http://localhost:9000` with `sonar-token`.
   - Global env `GCP_PROJECT`, `STAGING_URL`, `PROD_URL`.
5. Security → Git host key verification: *accept first connection*. (Debt: pin GitHub's published keys.)
6. Jobs:
   - Multibranch `unibite`: Git source, `github-read`, script `Jenkinsfile`, periodic scan 5 min.
   - Pipeline `unibite-rollback`: SCM, branch `main`, script `Jenkinsfile.rollback`. Its first build only
     registers the parameters.

## 9. Data operations
- **Migration** (one-shot, done 2026-12-15): `infra/scripts/migrate-mongo.sh`.
  - Required env: `OLD_URI OLD_DB NEW_PROD_URI NEW_STAGING_URI STAGING_PASSWORD_HASH`.
  - Refuses a non-empty `unibite_prod`.
  - Anonymizes staging in a local container.
  - Prints per-collection counts. Result: 9 collections, 41 users, old = prod = staging.
  - Add the operator IP to Atlas Network Access only for the run, then remove it.
- **Staging login:** every staging user shares one password (kept in the team password manager, not in git).
  Usernames are `user_<_id>`.
  - Reset by generating a bcrypt hash locally (check `compareSync` is `true`), then run `updateMany` from inside
    the staging `app` container. The VM is on the Atlas allowlist; laptops are not.
- **Search index:** after a fresh database, rebuild the ES index from inside the app container. This needs no
  admin credentials:
  ```bash
  sudo docker compose exec -T app node --input-type=module -e "import { connectDB } from './config/database.js'; import { syncFoodSearchIndex } from './services/foodService.js'; await connectDB(); console.log(await syncFoodSearchIndex()); process.exit(0)"
  ```

## 10. Alerts → first response
| Alert | First check |
|---|---|
| `EndpointDown` | `curl -v https://<fqdn>/health`; on the VM `docker compose ps`; nginx/cert renewal |
| `TargetDown` (app) | `docker compose logs --tail 100 app`; did a deploy just happen? (`history.log`) |
| `HighErrorRate` | Grafana *UniBite RED* → which route; if it started with a deploy → `unibite-rollback` |
| `HighLatencyP95` | Atlas/ES latency; `HighMemory` on the same env (ES heap + swap) |
| `DiskAlmostFull` | `docker system df`; registry cleanup keeps 15 images; logs are capped at 10 MB × 3 per container |
| `HighMemory` | ES heap 512 MB + app limit 768 MB on 4 GB VMs with 2 GB swap |

Monitoring runs on `ci`. If `ci` is down, no alert fires. Check the VM state first when things are quiet for too
long.

## 11. Known issues met during setup (and the fix)
| Symptom | Cause | Fix |
|---|---|---|
| `No inventory was parsed` | new shell, `ANSIBLE_CONFIG` not exported | section 0 |
| `docker pull` as deploy: helper not found | `docker-credential-gcloud` not on PATH on GCE Debian 12 | symlink in role `docker` |
| `/api/foods` 500, `/health` OK | `DATABASE_URL` without `/db` → driver used `test` | add DB name; secret version + redeploy |
| Atlas `bad auth` | stale shell variable after a password reset | re-export; test host/user/password separately |
| `E11000 dup key {phone: null}` while anonymizing | real `phone` unique index is not sparse | unique temporary values first (`tmp_<_id>`) |
| Sonar webhook "Invalid URL" | SSRF protection | allowed address `172.17.0.1` only |
| Scanner "Unable to create /tmp/.scannerwork" | image dir owned by the image's user | `-Dsonar.working.directory` in workspace |
| Jenkins `Permission denied (publickey)` | deploy key/credential mismatch | regenerate, verify with `ssh -T`, then paste |
| Pipeline red at *Trivy fs* on 2026-12-15 | `.trivyignore` entry expired (by design) | re-review, record the compensating control, new expiry |

## Acceptance evidence
_Filled in Task 13: command + result for each of the 10 acceptance criteria._
