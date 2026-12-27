#!/usr/bin/env bash
# Runs one check and keeps what it says: check.sh <log> <script>. The log ends in .passed or .failed.
set -uo pipefail
log="$1"
script="$2"

# What the controller is run with is no business of a linter, its token least of all.
for name in "${!ANSIBLE_@}" "${!CI_@}"; do unset "$name"; done

if bash --noprofile --norc -eo pipefail "$script" >"$log" 2>&1; then
  mv -- "$log" "$log.passed"
else
  code=$?
  mv -- "$log" "$log.failed"
  exit "$code"
fi
