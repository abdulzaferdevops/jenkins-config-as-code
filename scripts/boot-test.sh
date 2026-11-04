#!/bin/bash
# boot-test.sh <image>
#
# Proves the image boots into the Jenkins this repository describes:
#   - starts a throwaway container with DUMMY secrets, no network, no Docker socket,
#     no volume (so nothing real can be touched)
#   - fails on any Configuration as Code error or plugin that does not load
#   - asks the new Jenkins' API for its jobs and credential IDs and compares them
#     with what casc/ declares
set -euo pipefail

image="${1:?usage: boot-test.sh <image>}"
expected_jobs="app-server-podman-deploy blue-green-nginx-deploy docker-build-push-ocir jenkins-config-as-code jenkins-flask-api-pipeline jenkins-java-app-pipeline jenkins-pr-checks-security-gates jenkins-shared-library jenkins-static-site-deploy"
expected_creds="app-server-deploy github-pr-checks github-webhook-secret ocir-push"
secrets="JENKINS_ADMIN_PASSWORD APP_SERVER_DEPLOY_KEY GITHUB_WEBHOOK_SECRET OCIR_USERNAME OCIR_PASSWORD OCIR_NAMESPACE GITHUB_PR_CHECKS_TOKEN"

tmp=$(mktemp -d)
cid=""
cleanup() { [ -n "$cid" ] && docker rm -f "$cid" >/dev/null 2>&1; rm -rf "$tmp"; }
trap cleanup EXIT

# Dummy values only; readable by the jenkins user (uid 1000) inside the container
for name in $secrets; do
  printf 'boot-test-%s' "$name" > "$tmp/$name"
done
chmod 0644 "$tmp"/*
admin_pw=$(cat "$tmp/JENKINS_ADMIN_PASSWORD")

cid=$(docker create --network none --memory 1g \
  --label ci-labs.purpose=boot-test --label "ci-labs.build=${BUILD_NUMBER:-local}" \
  -e JENKINS_URL=http://localhost:8080/ \
  -e JAVA_OPTS="-Djenkins.install.runSetupWizard=false -Xmx512m" \
  "$image")
docker cp "$tmp/." "$cid:/run/secrets"
echo "boot test container: ${cid:0:12} (image $image)"
docker start "$cid" >/dev/null

started=$(date +%s)
up=no
for _ in $(seq 1 150); do
  logs=$(docker logs "$cid" 2>&1 || true)
  if grep -q 'Jenkins is fully up and running' <<<"$logs"; then up=yes; break; fi
  if [ "$(docker inspect -f '{{.State.Running}}' "$cid")" != "true" ]; then break; fi
  sleep 2
done
echo "startup: $(( $(date +%s) - started )) s"

# Fatal: Configuration as Code / Job DSL errors and plugins that do not load.
# Other SEVERE lines are shown but tolerated (e.g. update checks fail without a network).
problems=$(docker logs "$cid" 2>&1 | grep -E 'ConfiguratorException|UnknownAttributesException|Failed Loading plugin|Failed to initialize Jenkins|javaposse\.jobdsl.*Exception' || true)
other=$(docker logs "$cid" 2>&1 | grep 'SEVERE' | grep -vE 'ConfiguratorException' | head -10 || true)
[ -n "$other" ] && { echo "note: other SEVERE log lines (not fatal):"; printf '  %s\n' "$other"; }
if [ "$up" != yes ] || [ -n "$problems" ]; then
  echo "BOOT TEST FAILED (up=$up). Relevant log lines:"
  if [ -n "$problems" ]; then printf '%s\n' "$problems" | head -40; else docker logs --tail 60 "$cid" 2>&1; fi
  exit 1
fi
echo "Jenkins is up; no Configuration as Code or plugin errors in the log"

api() { docker exec "$cid" curl -fsS -u "admin:$admin_pw" "http://localhost:8080$1"; }
names() { grep -oE "\"$1\":\"[^\"]+\"" | cut -d'"' -f4 | sort | tr '\n' ' ' | sed 's/ $//'; }

jobs=$(api '/api/json?tree=jobs%5Bname%5D' | names name)
creds=$(api '/credentials/store/system/domain/_/api/json?tree=credentials%5Bid%5D' | names id)
version=$(docker exec "$cid" curl -sSI -u "admin:$admin_pw" http://localhost:8080/api/json 2>/dev/null | grep -i '^x-jenkins:' | tr -d '\r' || true)

echo "jobs:        $jobs"
echo "credentials: $creds"
[ -n "$version" ] && echo "$version"

fail=0
[ "$jobs" = "$expected_jobs" ]   || { echo "MISMATCH jobs - expected: $expected_jobs"; fail=1; }
[ "$creds" = "$expected_creds" ] || { echo "MISMATCH credentials - expected: $expected_creds"; fail=1; }
[ "$fail" = 0 ] || exit 1
echo "boot test passed: 9 jobs and 4 credentials exactly as declared in casc/"
