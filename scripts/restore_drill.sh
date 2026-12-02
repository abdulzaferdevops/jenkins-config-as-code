#!/bin/bash
# restore_drill.sh - Lab 9: prove that the code + the latest backup bring Jenkins back.
# Runs as root on the Jenkins host, NEXT TO the live controller (which is not touched).
#
#   start [image]   download the backup (read link in /etc/ci-lab/restore.par), decrypt,
#                   restore it into a NEW volume, start a second Jenkins from the
#                   Configuration-as-Code image on 127.0.0.1:8081, check jobs and build
#                   history, run one real pipeline, and report how long each step took
#   stop            remove the drill container, its volume, its secrets and the read link
#
# The drill's credentials are PLACEHOLDERS: it can check out public repositories and run
# pipelines, but cannot deploy anywhere or post to GitHub. In a real recovery the files in
# /run/secrets come from the password manager instead.
#
# Usage (Git Bash):
#   tr -d '\r' < scripts/restore_drill.sh | ssh -i ../../ci-lab opc@79.76.22.150 "sudo bash -s -- start"
#   tr -d '\r' < scripts/restore_drill.sh | ssh -i ../../ci-lab opc@79.76.22.150 "sudo bash -s -- stop"
set -euo pipefail

MODE="${1:?mode: start [image] | stop}"
IMAGE="${2:-jenkins-ci-lab:casc-latest}"
NAME=jenkins-drill
VOLUME=jenkins-drill-home
PORT=8081
SECRETS=/etc/ci-lab/drill-secrets
PAR_FILE=/etc/ci-lab/restore.par
PASS_FILE=/etc/ci-lab/backup.pass
PROOF_JOB=jenkins-shared-library
say() { echo "[drill] $*"; }
now() { date +%s; }

if [ "$MODE" = stop ]; then
  docker rm -f "$NAME" >/dev/null 2>&1 && say "container removed" || say "no container"
  docker volume rm "$VOLUME" >/dev/null 2>&1 && say "volume removed" || say "no volume"
  rm -rf "$SECRETS" "$PAR_FILE"
  say "drill secrets and read link removed; the live Jenkins was never touched"
  exit 0
fi
[ "$MODE" = start ] || { echo "usage: start [image] | stop"; exit 2; }

docker ps -a --format '{{.Names}}' | grep -qx "$NAME" && { say "ABORT: a drill is already running - run 'stop' first"; exit 1; }
docker volume inspect "$VOLUME" >/dev/null 2>&1 && { say "ABORT: volume $VOLUME exists - run 'stop' first"; exit 1; }
[ -s "$PAR_FILE" ]  || { say "ABORT: $PAR_FILE missing (jenkins_backups.py read-par)"; exit 1; }
[ -s "$PASS_FILE" ] || { say "ABORT: $PASS_FILE missing (the backup passphrase)"; exit 1; }
docker image inspect "$IMAGE" >/dev/null 2>&1 || { say "ABORT: image $IMAGE not found (it is built by the jenkins-config-as-code job)"; exit 1; }
say "image: $IMAGE ($(docker image inspect -f '{{.Id}}' "$IMAGE" | cut -c8-19))"

WORK=$(mktemp -d /var/tmp/ci-lab-drill.XXXXXX)
trap 'rm -rf "$WORK"' EXIT
umask 077
t0=$(now)

# 1. Download and decrypt the backup
code=$(curl -sS -o "$WORK/backup.enc" -w '%{http_code}' "$(tr -d '\r\n' < "$PAR_FILE")") || code=000
[ "$code" = 200 ] || { say "ABORT: download failed (HTTP $code) - the read link lasts 1 hour"; exit 1; }
say "downloaded $(awk -v s="$(stat -c %s "$WORK/backup.enc")" 'BEGIN{printf "%.1f", s/1048576}') MB, sha256 $(sha256sum "$WORK/backup.enc" | cut -c1-16)…"
openssl enc -d -aes-256-cbc -pbkdf2 -iter 200000 -pass "file:$PASS_FILE" -in "$WORK/backup.enc" -out "$WORK/home.tar.gz"
t_download=$(now)

# 2. Restore into a new volume (as the jenkins user, uid 1000)
docker volume create --label ci-labs.purpose=restore-drill "$VOLUME" >/dev/null
docker run --rm -i --user 0:0 --network none -v "$VOLUME":/restore --entrypoint sh "$IMAGE" \
  -c 'tar --numeric-owner -xzf - -C /restore && chown -R 1000:1000 /restore && find /restore -type f | wc -l' \
  < "$WORK/home.tar.gz" | sed 's/^/[drill] files restored: /'
t_restore=$(now)

# 3. Secrets: placeholders + a random admin password for this drill only
mkdir -p "$SECRETS"
for v in APP_SERVER_DEPLOY_KEY GITHUB_WEBHOOK_SECRET OCIR_USERNAME OCIR_PASSWORD OCIR_NAMESPACE GITHUB_PR_CHECKS_TOKEN; do
  printf 'drill-placeholder' > "$SECRETS/$v"
done
openssl rand -hex 16 | tr -d '\n' > "$SECRETS/JENKINS_ADMIN_PASSWORD"
chown -R 1000:1000 "$SECRETS"; chmod 0700 "$SECRETS"; chmod 0400 "$SECRETS"/*
ADMIN_PW=$(cat "$SECRETS/JENKINS_ADMIN_PASSWORD")

# 4. Start the second Jenkins (local port only; same Docker access as the live one)
docker run -d --name "$NAME" --label ci-labs.purpose=restore-drill \
  -p 127.0.0.1:$PORT:8080 --memory 1500m \
  -v "$VOLUME":/var/jenkins_home \
  -v /var/run/docker.sock:/var/run/docker.sock --group-add "$(stat -c %g /var/run/docker.sock)" \
  -v "$SECRETS":/run/secrets:ro \
  -e JENKINS_URL="http://127.0.0.1:$PORT/" \
  -e JAVA_OPTS="-Djenkins.install.runSetupWizard=false -Xmx768m" \
  "$IMAGE" >/dev/null
up=no
for _ in $(seq 1 300); do
  if docker logs "$NAME" 2>&1 | grep -q 'Jenkins is fully up and running'; then up=yes; break; fi
  [ "$(docker inspect -f '{{.State.Running}}' "$NAME")" = true ] || break
  sleep 2
done
t_up=$(now)
errors=$(docker logs "$NAME" 2>&1 | grep -E 'ConfiguratorException|Failed Loading plugin|Failed to initialize Jenkins' || true)
if [ "$up" != yes ] || [ -n "$errors" ]; then
  say "DRILL FAILED: Jenkins did not start cleanly"; printf '%s\n' "${errors:-$(docker logs --tail 40 "$NAME" 2>&1)}" | head -40
  exit 1
fi
say "Jenkins is up on 127.0.0.1:$PORT"

# 5. What came back: jobs and their build history (from the backup)
J="http://127.0.0.1:$PORT"
api() { curl -fsS -u "admin:$ADMIN_PW" "$J$1"; }
api '/api/json?tree=jobs%5Bname,lastBuild%5Bnumber%5D%5D' \
  | grep -oE '"name":"[^"]+"(,"lastBuild":(null|\{[^}]*\}))?' \
  | sed -E 's/"name":"([^"]+)"/\1/; s/,"lastBuild":null/  (no builds)/; s/,"lastBuild":\{[^}]*"number":([0-9]+)[^}]*\}/  last build #\1/' \
  | sed 's/^/[drill]   /'

# 6. Proof: run one real pipeline on the restored Jenkins
before=$(api "/job/$PROOF_JOB/api/json?tree=lastBuild%5Bnumber%5D" | grep -oE '"number":[0-9]+' | cut -d: -f2 || echo 0)
crumb_json=$(curl -fsS -c "$WORK/cookies" -u "admin:$ADMIN_PW" "$J/crumbIssuer/api/json")
crumb_field=$(printf '%s' "$crumb_json" | sed -E 's/.*"crumbRequestField":"([^"]+)".*/\1/')
crumb=$(printf '%s' "$crumb_json" | sed -E 's/.*"crumb":"([^"]+)".*/\1/')
code=$(curl -sS -o /dev/null -w '%{http_code}' -b "$WORK/cookies" -u "admin:$ADMIN_PW" \
       -H "$crumb_field: $crumb" -X POST "$J/job/$PROOF_JOB/build")
[ "$code" = 201 ] || { say "DRILL FAILED: could not start $PROOF_JOB (HTTP $code)"; exit 1; }
say "started $PROOF_JOB (last restored build was #${before:-none})"
result=""
for _ in $(seq 1 180); do
  b=$(api "/job/$PROOF_JOB/lastBuild/api/json?tree=number,building,result,duration" || true)
  n=$(printf '%s' "$b" | grep -oE '"number":[0-9]+' | cut -d: -f2 || true)
  if [ -n "$n" ] && [ "$n" -gt "${before:-0}" ] && printf '%s' "$b" | grep -q '"building":false'; then
    result=$(printf '%s' "$b" | grep -oE '"result":"[A-Z]+"' | cut -d'"' -f4)
    break
  fi
  sleep 5
done
t_proof=$(now)
say "proof build $PROOF_JOB #${n:-?}: ${result:-TIMED OUT}"

echo
say "RESTORE DRILL $([ "$result" = SUCCESS ] && echo PASSED || echo FAILED)"
say "  download + decrypt   $(( t_download - t0 )) s"
say "  restore into volume  $(( t_restore - t_download )) s"
say "  Jenkins start-up     $(( t_up - t_restore )) s"
say "  ready to build       $(( t_up - t0 )) s   <- recovery time (RTO) to a working controller"
say "  proof pipeline       $(( t_proof - t_up )) s"
say "Look around:  ssh -i ci-lab -L $PORT:127.0.0.1:$PORT opc@<host>  then open http://localhost:$PORT"
say "admin password for this drill:  sudo cat $SECRETS/JENKINS_ADMIN_PASSWORD"
say "Clean up afterwards with:  restore_drill.sh stop"
[ "$result" = SUCCESS ]
