# shellcheck shell=bash
# Written by .github/scripts/gates.rb from reusable-docs.yml; do not edit.
tarball="typos-v$TYPOS_VERSION-x86_64-unknown-linux-musl.tar.gz"
curl -fsSLO --retry 5 --retry-all-errors --retry-delay 5 "https://github.com/crate-ci/typos/releases/download/v$TYPOS_VERSION/$tarball"
echo "$TYPOS_SHA256  $tarball" | sha256sum -c -
tar xzf "$tarball" ./typos
sudo install typos /usr/local/bin/typos
