#!/usr/bin/env bash
set -euo pipefail

for test in tests/*.rb; do
  echo "== $test"
  ruby "$test"
done
