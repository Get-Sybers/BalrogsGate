# shellcheck shell=bash
# Written by .github/scripts/gates.rb from reusable-ansible.yml; do not edit.
config=()
[[ -f .github/.ansible-lint ]] && config=(-c .github/.ansible-lint)
ansible-lint --profile production "${config[@]}"
