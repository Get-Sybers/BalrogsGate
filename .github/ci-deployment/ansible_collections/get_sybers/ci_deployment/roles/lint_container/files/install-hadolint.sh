# shellcheck shell=bash
# Written by .github/scripts/gates.rb from reusable-container.yml; do not edit.
curl -fsSL --retry 5 --retry-all-errors --retry-delay 5 -o hadolint "https://github.com/hadolint/hadolint/releases/download/v$HADOLINT_VERSION/hadolint-linux-x86_64"
echo "$HADOLINT_SHA256  hadolint" | sha256sum -c -
sudo install hadolint /usr/local/bin/hadolint
