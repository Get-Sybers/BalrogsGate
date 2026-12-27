#!/usr/bin/env bash
# Every scenario of every collection, side by side.
# With a collection and the name of a scenario, that one alone. Needs molecule beside the pinned Ansible
# (requirements.txt, test-requirements.txt), Go, gh, and CI_GITHUB_TOKEN for pre_commit_go.
set -euo pipefail

if (($# == 0)); then
  find ansible_collections -path '*/extensions/molecule/*/molecule.yml' -printf '%h\n' | sort \
    | sed -E 's|^ansible_collections/get_sybers/([^/]+)/extensions/molecule/|\1 |' | xargs -L 1 -P "${JOBS:-4}" bash "$0"
  exit
fi

collection=$1
scenario=$2
log="$(mktemp)"
trap 'rm -f -- "$log"' EXIT
export ANSIBLE_FORCE_COLOR=0 PY_COLORS=0
if (cd "ansible_collections/get_sybers/$collection" && molecule test --scenario-name "$scenario") >"$log" 2>&1; then
  echo "passed $scenario ($SECONDS s)"
else
  echo "FAILED $scenario ($SECONDS s)"
  sed "s/^/    /" "$log" | tail -n 80
  exit 1
fi
