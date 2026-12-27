# shellcheck shell=bash
# Written by .github/scripts/gates.rb from reusable-lint.yml; do not edit.
tarball="scc_Linux_x86_64.tar.gz"
curl -fsSLO --retry 5 --retry-all-errors --retry-delay 5 "https://github.com/boyter/scc/releases/download/v$SCC_VERSION/$tarball"
echo "$SCC_SHA256  $tarball" | sha256sum -c -
tar xzf "$tarball" scc
sudo install scc /usr/local/bin/scc
