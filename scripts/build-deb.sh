#!/usr/bin/env bash
set -euo pipefail
cd /workspace
mkdir -p dist deb-artifacts
version=$(sed -n 's/^const Version = "\([0-9.]*\)".*/\1/p' main.go)
test -n "$version"
case "$1" in
  build)
    GOOS=linux GOARCH=amd64 CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o dist/syspulse .
    if readelf -l dist/syspulse | grep -q INTERP; then
      echo "Binary must be statically linked" >&2
      exit 1
    fi
    dist/syspulse --version | tee deb-artifacts/binary-version.txt
    go version -m dist/syspulse | tee deb-artifacts/build-info.txt
    ;;
  package)
    package_root="build/syspulse_${version}"
    mkdir -p "$package_root/DEBIAN" "$package_root/usr/bin"
    install -m 755 dist/syspulse "$package_root/usr/bin/syspulse"
    cat > "$package_root/DEBIAN/control" <<EOF
Package: syspulse
Version: ${version}
Section: utils
Priority: optional
Architecture: amd64
Maintainer: DevOps Team <devops@example.com>
Description: Lightweight CLI tool for a system health snapshot
 Reads /proc and reports uptime, load average and memory info.
Depends: libc6 (>= 2.17)
EOF
    chmod 644 "$package_root/DEBIAN/control"
    dpkg-deb --build --root-owner-group "$package_root" "dist/syspulse_${version}_amd64.deb"
    dpkg-deb --info "dist/syspulse_${version}_amd64.deb" | tee deb-artifacts/package-info.txt
    dpkg-deb --contents "dist/syspulse_${version}_amd64.deb" | tee deb-artifacts/package-files.txt
    test "$(dpkg-deb --field "dist/syspulse_${version}_amd64.deb" Version)" = "$version"
    ;;
esac
