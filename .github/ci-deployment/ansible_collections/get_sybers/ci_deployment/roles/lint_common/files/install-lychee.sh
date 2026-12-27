# shellcheck shell=bash
# Written by .github/scripts/gates.rb from reusable-docs.yml; do not edit.
tarball="lychee-x86_64-unknown-linux-gnu.tar.gz"
curl -fsSLO --retry 5 --retry-all-errors --retry-delay 5 "https://github.com/lycheeverse/lychee/releases/download/lychee-v$LYCHEE_VERSION/$tarball"
echo "$LYCHEE_SHA256  $tarball" | sha256sum -c -
tar xzf "$tarball" "${tarball%.tar.gz}/lychee"
sudo install "${tarball%.tar.gz}/lychee" /usr/local/bin/lychee
