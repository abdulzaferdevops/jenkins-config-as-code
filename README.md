# jenkins-config-as-code

The Jenkins controller behind the CI/CD labs, rebuilt from code. A pinned image, a pinned
plugin list, the whole system configuration as YAML and every job as Job DSL, all in Git,
with no secrets in the repository. Daily backups go to OCI Object Storage, and a restore
drill proves the two together bring Jenkins back.

Lab 9 of a series of CI/CD labs on OCI (GitHub · Jenkins · Docker · Oracle Linux).

## What is in the repository

| Path | What it holds |
|:--|:--|
| `Dockerfile` | Official Jenkins LTS **2.541.3** (Java 17) + Docker CLI/buildx from the pinned `docker:29.9.1-cli` image |
| `plugins.txt` | Every plugin pinned to the exact version running on the controller |
| `casc/jenkins.yaml` | Configuration as Code: security, global variables, credentials (as `${PLACEHOLDERS}`), GitHub webhook settings, the `ci-labs` trusted library |
| `casc/jobs.groovy` | Job DSL: the eight lab pipeline jobs and the Lab 8 multibranch job |
| `scripts/boot-test.sh` | Boots the image with dummy secrets and checks the jobs and credentials it ends up with |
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

## Results

[FILL: after the backup and restore drill]

## Licence

MIT
