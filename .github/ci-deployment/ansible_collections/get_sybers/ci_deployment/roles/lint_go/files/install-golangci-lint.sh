# shellcheck shell=bash
# Written by .github/scripts/gates.rb from reusable-go.yml; do not edit.
archive="golangci-lint-${REV#v}-linux-amd64"
curl -fsSLO --retry 5 --retry-all-errors --retry-delay 5 "https://github.com/golangci/golangci-lint/releases/download/$REV/$archive.tar.gz"
for attempt in 1 2 3; do
  if gh attestation verify "$archive.tar.gz" --repo golangci/golangci-lint --signer-workflow golangci/golangci-lint/.github/workflows/release.yml --source-ref "refs/tags/$REV"; then break; fi
  echo "Attempt $attempt failed."
  if ((attempt == 3)); then
    echo "::error::GitHub has no record that golangci-lint's own release workflow built $archive.tar.gz for $REV. An old release may lack one: pin a newer one."
    exit 1
  fi
  sleep $((attempt * 15))
done
tar xzf "$archive.tar.gz" "$archive/golangci-lint"
sudo install "$archive/golangci-lint" /usr/local/bin/golangci-lint
