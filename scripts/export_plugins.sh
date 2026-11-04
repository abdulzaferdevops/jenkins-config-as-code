#!/bin/bash
# export_plugins.sh - prints the live controller's plugins as pinned "name:version" lines
# (the format of plugins.txt). Read-only. Diagnostics go to stderr, so stdout is clean.
#
# Usage (Git Bash, from the repository folder):
#   tr -d '\r' < scripts/export_plugins.sh | ssh -i ../../ci-lab opc@79.76.22.150 "sudo bash -s" > plugins.txt
set -euo pipefail

C=jenkins
docker exec "$C" sh -c '
  for m in /var/jenkins_home/plugins/*/META-INF/MANIFEST.MF; do
    n=$(grep -m1 "^Short-Name:" "$m" | cut -d" " -f2 | tr -d "\r")
    v=$(grep -m1 "^Plugin-Version:" "$m" | cut -d" " -f2 | tr -d "\r")
    echo "$n:$v"
  done' | sort

{
  echo "plugins exported: $(docker exec "$C" sh -c 'ls -d /var/jenkins_home/plugins/*/ | wc -l')"
  for p in configuration-as-code job-dsl; do
    docker exec "$C" sh -c "test -d /var/jenkins_home/plugins/$p" && echo "  $p: installed" || echo "  $p: MISSING"
  done
  echo "container user: $(docker inspect -f '{{.Config.User}}' "$C") | group-add: $(docker inspect -f '{{json .HostConfig.GroupAdd}}' "$C")"
  echo "docker.sock on host: $(stat -c '%U:%G %a' /var/run/docker.sock) | inside container: $(docker exec "$C" id)"
} >&2
