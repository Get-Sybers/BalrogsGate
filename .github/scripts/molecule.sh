#!/usr/bin/env bash
# Every scenario of every lint role, side by side: `molecule test` with its check that a second run changes nothing.
# Needs molecule beside the pinned Ansible (molecule-requirements.txt), Go, gh and CI_GITHUB_TOKEN for lint_go.
set -euo pipefail

roles="$PWD/.github/ci-deployment/ansible_collections/get_sybers/ci_deployment/roles"
logs="$(mktemp -d)"
trap 'rm -rf -- "$logs"' EXIT
export roles logs ANSIBLE_FORCE_COLOR=0 PY_COLORS=0

run() {
  local role="${1%% *}" scenario="${1##* }" began=$SECONDS ending=passed
  (cd "$roles/$role" && molecule test --scenario-name "$scenario") >"$logs/$role-$scenario" 2>&1 || ending=FAILED
  echo "$ending $role $scenario ($((SECONDS - began)) s)"
  if [[ "$ending" == FAILED ]]; then
    sed "s/^/    /" "$logs/$role-$scenario" | tail -n 80
    return 1
  fi
}
export -f run

find "$roles" -path '*/molecule/*/molecule.yml' -printf '%P\n' | sort | awk -F/ '{ print $1, $3 }' \
  | xargs -d '\n' -P "${JOBS:-4}" -I{} bash -c 'run "$1"' _ {}
