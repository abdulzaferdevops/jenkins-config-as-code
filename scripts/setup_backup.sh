#!/bin/bash
# setup_backup.sh - Lab 9: daily, encrypted JENKINS_HOME backups to OCI Object Storage.
# Runs as root on the Jenkins server. Idempotent.
#
# Needs /etc/ci-lab/backup.par: the write-only upload link from jenkins_backups.py setup.
# Creates /etc/ci-lab/backup.pass (random, root-only) on the first run: COPY IT to your
# password manager - without it a backup cannot be decrypted.
#
# Installs:
#   /usr/local/sbin/ci-lab-jenkins-backup     the backup itself
#   ci-lab-jenkins-backup.service + .timer    daily at 02:30 Muscat (22:30 UTC)
# and runs one backup straight away.
#
# Usage (Git Bash):  tr -d '\r' < scripts/setup_backup.sh | ssh -i ../../ci-lab opc@79.76.22.150 "sudo bash -s"
set -euo pipefail

say() { echo "[$(hostname -s)] $*"; }
[ -s /etc/ci-lab/backup.par ] || { say "ABORT: /etc/ci-lab/backup.par missing - copy the upload link first"; exit 1; }
chmod 0600 /etc/ci-lab/backup.par

if [ ! -s /etc/ci-lab/backup.pass ]; then
  ( umask 077; openssl rand -base64 48 | tr -d '\n' > /etc/ci-lab/backup.pass )
  say "created /etc/ci-lab/backup.pass - copy it to your password manager (sudo cat /etc/ci-lab/backup.pass)"
else
  say "keeping existing /etc/ci-lab/backup.pass"
fi

cat > /usr/local/sbin/ci-lab-jenkins-backup.tmp <<'BACKUP_EOF'
#!/bin/bash
# ci-lab-jenkins-backup - Lab 9: back up JENKINS_HOME to OCI Object Storage.
#   tar (without what is rebuilt from code) -> gzip -> AES-256 (openssl, PBKDF2) -> PUT via a
#   write-only pre-authenticated request. Installed by setup_backup.sh.
set -euo pipefail
umask 077
VOLUME=jenkins-data
HOME_DIR=$(docker volume inspect -f '{{.Mountpoint}}' "$VOLUME")
PAR=$(tr -d '\r\n' < /etc/ci-lab/backup.par)
PASS_FILE=/etc/ci-lab/backup.pass
HOST=$(hostname -s)
TS=$(date -u +%Y%m%dT%H%M%SZ)
NAME="jenkins/$HOST/jenkins-home-$TS.tar.gz.enc"
WORK=$(mktemp -d /var/tmp/ci-lab-backup.XXXXXX)
trap 'rm -rf "$WORK"' EXIT
start=$(date +%s)

# Left out: rebuilt from code (plugins, war) or disposable (workspaces, caches, logs).
# Jenkins keeps running, so tar may report "file changed as we read it" (exit 1): accepted.
rc=0
tar -C "$HOME_DIR" --numeric-owner --warning=no-file-changed --warning=no-file-removed \
    --exclude=./plugins --exclude=./war --exclude=./workspace --exclude=./caches \
    --exclude=./.m2 --exclude=./.cache --exclude=./logs --exclude=./.casc-export \
    -czf "$WORK/home.tar.gz" . || rc=$?
[ "$rc" -le 1 ] || { echo "tar failed ($rc)"; exit 1; }
files=$(tar -tzf "$WORK/home.tar.gz" | wc -l)

openssl enc -aes-256-cbc -pbkdf2 -iter 200000 -salt -pass "file:$PASS_FILE" \
  -in "$WORK/home.tar.gz" -out "$WORK/backup.enc"
sha=$(sha256sum "$WORK/backup.enc" | cut -d' ' -f1)
size=$(stat -c %s "$WORK/backup.enc")

url="${PAR%/}/$(printf '%s' "$NAME" | sed 's#/#%2F#g')"
code=$(curl -sS -o "$WORK/resp" -w '%{http_code}' -X PUT -T "$WORK/backup.enc" \
       -H 'Content-Type: application/octet-stream' "$url") || code=000
if [ "$code" != 200 ]; then
  echo "UPLOAD FAILED: HTTP $code $(head -c 300 "$WORK/resp" 2>/dev/null)"
  exit 1
fi
echo "BACKUP OK name=$NAME files=$files size_mb=$(awk -v s="$size" 'BEGIN{printf "%.1f", s/1048576}') sha256=$sha seconds=$(( $(date +%s) - start ))"
BACKUP_EOF
install -o root -g root -m 0700 /usr/local/sbin/ci-lab-jenkins-backup.tmp /usr/local/sbin/ci-lab-jenkins-backup
rm -f /usr/local/sbin/ci-lab-jenkins-backup.tmp
bash -n /usr/local/sbin/ci-lab-jenkins-backup

cat > /etc/systemd/system/ci-lab-jenkins-backup.service <<'EOF'
[Unit]
Description=Lab 9 - back up JENKINS_HOME to OCI Object Storage
After=docker.service network-online.target
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=/usr/local/sbin/ci-lab-jenkins-backup
Nice=10
IOSchedulingClass=idle
EOF

cat > /etc/systemd/system/ci-lab-jenkins-backup.timer <<'EOF'
[Unit]
Description=Lab 9 - daily Jenkins backup (02:30 Muscat)

[Timer]
OnCalendar=*-*-* 22:30:00 UTC
RandomizedDelaySec=15m
Persistent=true

[Install]
WantedBy=timers.target
EOF

systemctl daemon-reload
systemctl enable --now ci-lab-jenkins-backup.timer >/dev/null
say "timer: $(systemctl list-timers ci-lab-jenkins-backup.timer --no-legend | awk '{print "next run", $1, $2, $3}')"

say "running the first backup now..."
if systemctl start ci-lab-jenkins-backup.service; then
  journalctl -u ci-lab-jenkins-backup.service -n 3 --no-pager -o cat | grep -E 'BACKUP OK|FAILED' || true
  say "DONE"
else
  journalctl -u ci-lab-jenkins-backup.service -n 15 --no-pager -o cat
  say "FIRST BACKUP FAILED - see the lines above"
  exit 1
fi
