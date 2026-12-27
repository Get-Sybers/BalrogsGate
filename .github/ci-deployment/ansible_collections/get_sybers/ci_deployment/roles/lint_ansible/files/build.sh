# shellcheck shell=bash
# Written by .github/scripts/gates.rb from reusable-ansible.yml; do not edit.
ansible-galaxy collection build --force --output-path "$RUNNER_TEMP/dist"
