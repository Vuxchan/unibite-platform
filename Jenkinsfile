// UniBite backend pipeline (multibranch, runs on the ci VM).
//
//   every branch : Gitleaks -> Test -> Trivy fs -> Build -> Trivy image          (nothing leaves the VM)
//   main only    : + Sonar + Quality Gate -> Push -> Deploy staging -> Smoke
//                  -> manual approval (no executor held) -> Deploy prod -> Smoke
//
// One image per commit, tagged with the commit SHA, promoted unchanged from staging to prod.
// Jenkins global env (Manage Jenkins > System): GCP_PROJECT, STAGING_URL, PROD_URL.

STAGING_HOST = '10.10.0.20'
PROD_HOST = '10.10.0.30'
TRIVY = 'aquasec/trivy:0.77.0'

// Discord message. Text goes through an env var + json.dumps, never through shell/JSON string
// interpolation, so a commit message cannot break the payload or inject shell.
def notify(String msg) {
  withCredentials([string(credentialsId: 'discord-webhook', variable: 'HOOK')]) {
    withEnv(["MSG=${msg}"]) {
      sh '''python3 -c 'import json, os; print(json.dumps({"content": os.environ["MSG"][:1900]}))' \
            | curl -fsS -H 'Content-Type: application/json' -d @- "$HOOK" >/dev/null || true'''
    }
  }
}

// deploy.sh contract (Task 7): 0 = healthy, 1 = failed but auto-rolled back, 2 = failed, NOT rolled back.
def deployTo(String envName, String host) {
  int rc = sh(returnStatus: true, script: """
    ssh -o BatchMode=yes deploy@${host} \
      'BUILD_USER=jenkins:${env.JOB_NAME}#${env.BUILD_NUMBER} /opt/unibite/deploy.sh ${env.IMAGE}'
  """)
  if (rc == 1) {
    notify("⚠️ AUTO-ROLLBACK on ${envName}: ${env.SHA} failed its health check, previous image restored. ${env.BUILD_URL}")
    error("deploy to ${envName} failed; auto-rolled back")
  }
  if (rc != 0) {
    notify("🚨 ${envName}: deploy of ${env.SHA} failed and could NOT roll back (exit ${rc}). Act now. ${env.BUILD_URL}")
    error("deploy to ${envName} failed without rollback (exit ${rc})")
  }
}

// From outside, through DNS + TLS + nginx: the right version is live AND a DB-backed endpoint works
// (/health alone stayed green while every DB query failed in Task 7).
def smoke(String url) {
  sh """
    curl -fsS --retry 5 --retry-delay 3 --retry-all-errors ${url}/health | grep -q '"version":"${env.SHA}"'
    curl -fsS -o /dev/null --retry 3 --retry-delay 3 ${url}/api/foods
  """
}

pipeline {
  agent none
  options {
    timestamps()
    disableConcurrentBuilds()          // two deploys of the same env must never interleave
    buildDiscarder(logRotator(numToKeepStr: '30'))
  }
  environment {
    REGISTRY = "asia-southeast1-docker.pkg.dev/${env.GCP_PROJECT}/unibite"
  }

  stages {
    stage('CI') {
      agent any
      stages {
        stage('Prepare') {
          steps {
            script {
              env.SHA = env.GIT_COMMIT.take(7)
              env.IMAGE = "${env.REGISTRY}/backend:${env.SHA}"
              env.LAST_STAGE = env.STAGE_NAME
            }
          }
        }

        stage('Gitleaks') {
          steps {
            script { env.LAST_STAGE = env.STAGE_NAME }
            // Whole history, not just the diff: a secret removed in a later commit is still leaked.
            // Only history reachable from this build's commit: the checkout fetches every branch and
            // gitleaks' default (--all) would fail main for a secret that lives only on another branch.
            // Runs as the jenkins uid so git does not refuse the repo ("dubious ownership").
            sh '''docker run --rm -u "$(id -u):$(id -g)" -v "$PWD:/repo:ro" zricethezav/gitleaks:v8.30.1 \
                    git /repo --redact --no-banner --exit-code 1 --gitleaks-ignore-path /repo/.gitleaksignore \
                    "--log-opts=--full-history HEAD"'''
          }
        }

        stage('Test') {
          steps {
            script { env.LAST_STAGE = env.STAGE_NAME }
            // Same Node as the runtime image; produces be/coverage/lcov.info for Sonar.
            sh '''docker run --rm -u "$(id -u):$(id -g)" -e HOME=/tmp -e COREPACK_HOME=/tmp/corepack \
                    -v "$PWD/be:/app" -w /app node:24.23-alpine \
                    sh -c "corepack pnpm install --frozen-lockfile && corepack pnpm test"'''
          }
        }

        stage('Sonar') {
          when { branch 'main' }       // SonarQube CE has no branch analysis: gate deploys, not merges
          steps {
            script { env.LAST_STAGE = env.STAGE_NAME }
            withSonarQubeEnv('sonarqube') {
              // Scanner joins the Sonar compose network (UI is bound to loopback only).
              // Whole repo mounted so SCM blame works and "new code" is computed correctly.
              // Working dir inside the workspace: the image's /tmp/.scannerwork belongs to its own
              // user (not the jenkins uid), and waitForQualityGate reads report-task.txt from here.
              sh '''docker run --rm -u "$(id -u):$(id -g)" --network sonarqube_default \
                      -e SONAR_TOKEN="$SONAR_AUTH_TOKEN" -e SONAR_USER_HOME=/tmp/.sonar \
                      -v "$PWD:/usr/src" sonarsource/sonar-scanner-cli:12.5 \
                      -Dsonar.host.url=http://sonarqube:9000 -Dsonar.projectBaseDir=/usr/src/be \
                      -Dsonar.working.directory=/usr/src/be/.scannerwork'''
            }
          }
        }

        stage('Quality Gate') {
          when { branch 'main' }
          steps {
            script { env.LAST_STAGE = env.STAGE_NAME }
            // Result arrives through the Sonar -> Jenkins webhook (Task 9).
            timeout(time: 5, unit: 'MINUTES') { waitForQualityGate abortPipeline: true }
          }
        }

        stage('Trivy fs') {
          steps {
            script { env.LAST_STAGE = env.STAGE_NAME }
            // Lockfile CVEs + Dockerfile misconfig, before spending time on a build.
            // --ignorefile is explicit: Trivy otherwise reads .trivyignore from its CWD (Task 4 lesson).
            sh """docker run --rm -v "\$PWD/be:/src:ro" -v trivy-cache:/root/.cache ${TRIVY} \
                    fs --quiet --scanners vuln,misconfig --severity HIGH,CRITICAL --ignore-unfixed \
                    --exit-code 1 --ignorefile /src/.trivyignore /src"""
          }
        }

        stage('Build') {
          steps {
            script { env.LAST_STAGE = env.STAGE_NAME }
            sh '''docker build --pull \
                    --label org.opencontainers.image.revision="$GIT_COMMIT" \
                    --label org.opencontainers.image.created="$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
                    -t "$IMAGE" be/'''
          }
        }

        stage('Trivy image') {
          steps {
            script { env.LAST_STAGE = env.STAGE_NAME }
            // Scan the exact image we will push (OS packages + node_modules inside it).
            // docker save + --input: Trivy never gets the Docker socket (socket = root on the host).
            sh """docker save "\$IMAGE" -o image.tar
                  docker run --rm -v "\$PWD/image.tar:/image.tar:ro" -v "\$PWD/be/.trivyignore:/ignore:ro" \
                    -v trivy-cache:/root/.cache ${TRIVY} image --quiet --input /image.tar \
                    --severity HIGH,CRITICAL --ignore-unfixed --exit-code 1 --ignorefile /ignore
                  rm -f image.tar"""
          }
        }

        stage('Push') {
          when { branch 'main' }
          steps {
            script { env.LAST_STAGE = env.STAGE_NAME }
            // Tags are immutable: a re-run of the same commit reuses the image that already passed.
            sh '''if docker manifest inspect "$IMAGE" >/dev/null 2>&1; then
                    echo "$IMAGE already in registry (immutable tag) - reusing it"
                  else
                    docker push "$IMAGE"
                  fi'''
          }
        }

        stage('Deploy staging') {
          when { branch 'main' }
          steps {
            script {
              env.LAST_STAGE = env.STAGE_NAME
              deployTo('staging', STAGING_HOST)
            }
          }
        }

        stage('Smoke staging') {
          when { branch 'main' }
          steps {
            script {
              env.LAST_STAGE = env.STAGE_NAME
              smoke(env.STAGING_URL)
              notify("✅ staging = ${env.SHA}. ⏳ prod is waiting for approval: ${env.BUILD_URL}input")
            }
          }
        }
      }
      post {
        cleanup { cleanWs() }
      }
    }

    stage('Approve prod') {
      when { branch 'main' }
      // agent none: waiting for a human must not occupy an executor for up to a day.
      steps {
        timeout(time: 1, unit: 'DAYS') {
          input message: "Deploy ${env.SHA} to prod?", ok: 'Deploy'
        }
      }
    }

    stage('Deploy prod') {
      when { branch 'main' }
      agent any
      options { skipDefaultCheckout() }   // prod needs only the image, which is already in the registry
      steps {
        script {
          env.LAST_STAGE = env.STAGE_NAME
          deployTo('prod', PROD_HOST)
          smoke(env.PROD_URL)
          notify("🚀 prod = ${env.SHA} (${env.BUILD_URL})")
        }
      }
    }
  }

  post {
    failure {
      node('') {
        script { notify("❌ ${env.JOB_NAME} #${env.BUILD_NUMBER} failed at stage '${env.LAST_STAGE}' (${env.SHA ?: 'n/a'}). ${env.BUILD_URL}") }
      }
    }
  }
}
