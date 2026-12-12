#!/usr/bin/env bash
set -euo pipefail
cd /workspace
version=$(sed -n 's/^const Version = "\([0-9.]*\)".*/\1/p' main.go)
package="dist/syspulse_${version}_amd64.deb"
repository="http://${NEXUS_HOST}:8081/repository/syspulse/"
# Nexus hosted APT accepts binary package deployment with HTTP POST.
curl --fail --silent --show-error \
  --user "${NEXUS_USER}:${NEXUS_PASSWORD}" \
  -H 'Content-Type: multipart/form-data' \
  --data-binary "@${package}" "$repository"
curl --fail --silent --show-error "${repository}dists/${APT_DIST}/Release" -o deb-artifacts/Release.txt
curl --fail --silent --show-error "${repository}dists/${APT_DIST}/InRelease" -o deb-artifacts/InRelease.txt
curl --fail --silent --show-error "${repository}dists/${APT_DIST}/${APT_COMPONENT}/binary-amd64/Packages" -o deb-artifacts/Packages.txt
grep -q '^Package: syspulse$' deb-artifacts/Packages.txt
grep -q "^Version: ${version}$" deb-artifacts/Packages.txt
echo "syspulse ${version} published; Release, InRelease and Packages verified."
