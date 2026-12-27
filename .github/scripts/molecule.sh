#!/usr/bin/env bash
# Every scenario of every lint role, side by side.
# With the name of a scenario, that one alone. Needs molecule beside the pinned Ansible
# (requirements.txt, test-requirements.txt), Go, gh, and CI_GITHUB_TOKEN for pre_commit_go.
set -euo pipefail

collection=ansible_collections/get_sybers/pre_commit
if (($# == 0)); then
  find "$collection/extensions/molecule" -name molecule.yml -printf '%h\n' | sort | xargs -n 1 basename \
    | xargs -n 1 -P "${JOBS:-4}" bash "$0"
  exit
fi

scenario=$1
log="$(mktemp)"
trap 'rm -f -- "$log"' EXIT
export ANSIBLE_FORCE_COLOR=0 PY_COLORS=0
if (cd "$collection" && molecule test --scenario-name "$scenario") >"$log" 2>&1; then
  echo "passed $scenario ($SECONDS s)"
else
  echo "FAILED $scenario ($SECONDS s)"
  sed "s/^/    /" "$log" | tail -n 80
  exit 1
fi
