# jenkins-config-as-code

The Jenkins controller behind the CI/CD labs, rebuilt from code. A pinned image, a pinned
plugin list, the whole system configuration as YAML and every job as Job DSL, all in Git,
with no secrets in the repository. Daily encrypted backups go to OCI Object Storage, and a
restore drill proves the two together bring Jenkins back.

Lab 9 of a series of CI/CD labs on OCI (GitHub · Jenkins · Docker · Oracle Linux).

## What is in the repository

| Path | What it holds |
|:--|:--|
| `Dockerfile` | Official Jenkins LTS **2.541.3** (Java 17) + Docker CLI/buildx from the pinned `docker:29.9.1-cli` image |
| `plugins.txt` | All 102 plugins pinned to the exact versions running on the controller |
| `casc/jenkins.yaml` | Configuration as Code: security, global variables, credentials (as `${PLACEHOLDERS}`), GitHub webhook settings, the `ci-labs` trusted library |
| `casc/jobs.groovy` | Job DSL: the eight lab pipeline jobs and the Lab 8 multibranch job |
| `scripts/boot-test.sh` | Boots the image with dummy secrets and checks the jobs and credentials it ends up with |
| `scripts/jenkins_backups.py` | Object Storage side (run from a laptop with the OCI SDK): bucket, retention, lifecycle, upload and restore links |
| `scripts/setup_backup.sh` | Installs the daily encrypted backup and its systemd timer on the Jenkins host |
| `scripts/restore_drill.sh` | Rebuilds a second Jenkins from the image and the latest backup, runs a pipeline, times it |
| `Jenkinsfile` | CI for all of the above |

## Secrets stay out of Git

`jenkins.yaml` refers to secrets by name only. At start-up, Configuration as Code reads each
`${NAME}` from a file of that name in `/run/secrets`, mounted read-only from the host:

| File in `/run/secrets` | Used for |
|:--|:--|
| `JENKINS_ADMIN_PASSWORD` | local `admin` user |
| `APP_SERVER_DEPLOY_KEY` | `app-server-deploy` SSH key (Labs 1–3, 5, 7) |
| `GITHUB_WEBHOOK_SECRET` | `github-webhook-secret`, webhook signature check |
| `OCIR_USERNAME`, `OCIR_PASSWORD`, `OCIR_NAMESPACE` | `ocir-push` and the `OCIR_NAMESPACE` variable (Labs 4, 5, 7) |
| `GITHUB_PR_CHECKS_TOKEN` | `github-pr-checks` (Lab 8) |

## CI: the configuration is tested before it is used

```mermaid
flowchart LR
  p[push] --> l[Lint<br/>hadolint, ShellCheck,<br/>plugins.txt format]
  l --> b[Build image<br/>jenkins-ci-lab:casc-&lt;sha&gt;]
  b --> t[Boot test<br/>dummy secrets, no network,<br/>no Docker socket]
  t -->|9 jobs + 4 credentials<br/>exactly as declared| ok[tag casc-latest]
```

`configuration-as-code: unknown: reject` makes a mistyped or removed setting stop Jenkins
from starting, so the boot test catches it. The test container has no network, no Docker
socket and no volume, so it cannot touch anything real.

## Backups: what the code cannot rebuild

Code rebuilds the controller; it cannot rebuild build history, job state or the users
directory. Those are backed up daily.

| | |
|:--|:--|
| Schedule | systemd timer, 02:30 Muscat (22:30 UTC) ± 15 min, catches up after downtime |
| Content | `JENKINS_HOME` **without** what code rebuilds or is disposable: plugins, war, workspaces, caches, logs. 432 MB becomes about **13 MB** |
| Encryption | AES-256 (OpenSSL, PBKDF2, 200 000 iterations) before upload; the passphrase is root-only on the host and kept in a password manager |
| Transport | `PUT` through a pre-authenticated request that can **only write**: no listing, no reading, expires after 90 days. No OCI API key on the server |
| Bucket | private; a **7-day retention rule** means nobody, including whoever holds the upload link, can delete or overwrite a backup for a week |

## Restore drill

`restore_drill.sh start` runs on the Jenkins host, beside the live controller, and never
touches it:

1. downloads the newest backup through a **1-hour, single-object read link**, then decrypts it
2. restores it into a **new** volume
3. starts a second Jenkins from the CI-tested `casc-latest` image on `127.0.0.1:8081`, with
   **placeholder credentials**, so it can run pipelines but cannot deploy or post to GitHub
4. lists the jobs and their restored build numbers
5. runs a real pipeline (`jenkins-shared-library`: 20 tests + ShellCheck) and times every step

`restore_drill.sh stop` removes the container, volume, drill secrets and read link.

## Results

| Check | Result |
|:--|:--|
| CI build `#1 f285c6c` | Image built from code; boot test passed: **9 jobs and 4 credentials exactly as declared** |
| First backup | **12.9 MB** encrypted, uploaded through the write-only link |
| Restore drill | **Passed**: 1 782 files restored; all 9 lab jobs back with their build history (for example Lab 5 at #9, Lab 7 at #8); proof pipeline `jenkins-shared-library #3`: **SUCCESS** |
| Recovery time | download + decrypt **0 s**, restore **2 s**, Jenkins start-up **17 s**: **19 s to a working controller**; proof pipeline 17 s |

The 19 seconds assume the image is already on the host, as it is after any CI run. Rebuilding
on a brand-new host also needs the image build (plugin download), which the CI job does.

## Licence

MIT
