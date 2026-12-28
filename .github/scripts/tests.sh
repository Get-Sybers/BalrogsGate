#!/usr/bin/env bash
# BalrogsGate's own tests of one stage. `lint` reads its files and starts nothing of it, `unit` runs one step of a workflow
# alone, with stand-ins for all around it, and `integration` lets the real parts work together. All of them report.
set -euo pipefail

# A step of a workflow answers with the tools of GitHub's runner. Anywhere else Ansible reads from GitHub's list which versions
# those are, and installs the ones that this machine has not.
if [[ "$1" != lint ]]; then
  if [[ -z "${ImageVersion:-}" ]]; then
    ansible-playbook get_sybers.pre_commit.install_tools
    export PATH="$PWD/.cache/tools/bin:$PATH"
  fi
  echo "== with $(jq --version) and $(yq --version)"
fi

status=0
for test in "tests/$1"/*.rb; do
  echo "== $test"
  ruby "$test" || status=1
done
exit "$status"
