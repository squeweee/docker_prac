#!/usr/bin/env bash
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
test ! -x /usr/bin/syspulse
# Existing Windows worktrees may retain CRLF despite updated Git attributes.
tr -d '\r' < /workspace/packaging/syspulse.asc > /usr/share/keyrings/syspulse.asc
chmod 644 /usr/share/keyrings/syspulse.asc
printf 'deb [signed-by=/usr/share/keyrings/syspulse.asc] http://%s:8081/repository/syspulse/ %s %s\n' \
  "$NEXUS_HOST" "$APT_DIST" "$APT_COMPONENT" > /etc/apt/sources.list.d/syspulse.list
# Only the repository under test is needed; libc6 is already in the clean Ubuntu image.
apt-get update -o Dir::Etc::sourcelist=sources.list.d/syspulse.list -o Dir::Etc::sourceparts=-
apt-get install -y --no-install-recommends syspulse
echo '---- package info ----'
dpkg -s syspulse | grep -E '^(Package|Version|Architecture)'
echo '---- package origin ----'
apt-cache policy syspulse
echo '---- run app ----'
expected=$(sed -n 's/^const Version = "\([0-9.]*\)".*/\1/p' /workspace/main.go)
test "$(syspulse --version)" = "syspulse ${expected}"
syspulse --version
syspulse -version
syspulse
