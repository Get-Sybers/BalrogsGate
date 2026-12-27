#!/usr/bin/env bash
# Every scenario of every lint role, side by side: `molecule test` with its check that a second run changes nothing.
# With the name of a role and of a scenario, that one alone. Needs molecule beside the pinned Ansible
# (molecule-requirements.txt), Go, gh, and CI_GITHUB_TOKEN for lint_go.
set -euo pipefail

roles=.github/ci-deployment/ansible_collections/get_sybers/ci_deployment/roles
if (($# == 0)); then
  find "$roles" -path '*/molecule/*/molecule.yml' -printf '%P\n' | sort | awk -F/ '{ print $1, $3 }' \
    | xargs -L 1 -P "${JOBS:-4}" bash "$0"
  exit
fi

role=$1 scenario=$2
log="$(mktemp)"
trap 'rm -f -- "$log"' EXIT
export ANSIBLE_FORCE_COLOR=0 PY_COLORS=0
if (cd "$roles/$role" && molecule test --scenario-name "$scenario") > "$log" 2>&1; then
  echo "passed $role $scenario ($SECONDS s)"
else
  echo "FAILED $role $scenario ($SECONDS s)"
  sed "s/^/    /" "$log" | tail -n 80
  exit 1
fi
