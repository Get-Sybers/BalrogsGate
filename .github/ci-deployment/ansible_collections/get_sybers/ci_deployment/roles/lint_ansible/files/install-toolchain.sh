# shellcheck shell=bash
# Written by .github/scripts/gates.rb from reusable-ansible.yml; do not edit.
config=.pre-commit-config.yaml
[[ -f .github/.pre-commit-config.yaml ]] && config=.github/.pre-commit-config.yaml
rev="$(yq -r '.repos[] | select(.repo == "https://github.com/ansible/ansible-lint") | .rev' "$config")"
if [[ ! "$rev" =~ ^v?[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
  echo "::error::.pre-commit-config.yaml must pin ansible-lint to a semantic version (got '$rev')"
  exit 1
fi
python3 -m pip install -r "$REQUIREMENTS" ${CORE:+"ansible-core==$CORE"} "ansible-lint==${rev#v}"
