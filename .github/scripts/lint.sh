#!/usr/bin/env bash
set -euo pipefail

scripts=(.github/scripts/*.sh)
for script in "${scripts[@]}"; do
  bash -n "$script"
done
shellcheck "${scripts[@]}"
go run github.com/rhysd/actionlint/cmd/actionlint@v1.7.12 \
  -ignore 'unexpected key "queue" for "concurrency" section' .github/workflows/*.yml templates/*.yml
