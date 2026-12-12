#!/usr/bin/env bash
set -euo pipefail
cd /workspace
version=$(sed -n 's/^const Version = "\([0-9.]*\)".*/\1/p' main.go)
package="dist/syspulse_${version}_amd64.deb"
checksum=$(sha256sum "$package" | cut -d ' ' -f 1)
repository="http://${NEXUS_HOST}:8081/repository/syspulse/"
# Nexus hosted APT accepts binary package deployment with HTTP POST.
curl --fail --silent --show-error \
  --user "${NEXUS_USER}:${NEXUS_PASSWORD}" \
  -H 'Content-Type: multipart/form-data' \
  --data-binary "@${package}" "$repository"
# Index generation is asynchronous; wait until the new version is indexed.
for attempt in $(seq 1 30); do
  if curl --fail --silent "${repository}dists/${APT_DIST}/Release" -o deb-artifacts/Release.txt &&
     curl --fail --silent "${repository}dists/${APT_DIST}/InRelease" -o deb-artifacts/InRelease.txt &&
     curl --fail --silent "${repository}dists/${APT_DIST}/${APT_COMPONENT}/binary-amd64/Packages.gz" | gzip -dc > deb-artifacts/Packages.txt &&
     grep -q "^Version: ${version}$" deb-artifacts/Packages.txt &&
     grep -q "^SHA256: ${checksum}$" deb-artifacts/Packages.txt; then
    break
  fi
  sleep 2
done
grep -q '^Package: syspulse$' deb-artifacts/Packages.txt
grep -q "^Version: ${version}$" deb-artifacts/Packages.txt
grep -q "^SHA256: ${checksum}$" deb-artifacts/Packages.txt
echo "syspulse ${version} published; Release, InRelease and Packages verified."
