#!/usr/bin/env bash
# BalrogsGate's own tests of one stage. `lint` reads its files and starts nothing of it, `unit` runs one step of a workflow
# alone, with stand-ins for all around it, and `integration` lets the real parts work together. All of them report.
set -euo pipefail

status=0
for test in "tests/$1"/*.rb; do
  echo "== $test"
  ruby "$test" || status=1
done
exit "$status"
