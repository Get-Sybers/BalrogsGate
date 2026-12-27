# shellcheck shell=bash
# Written by .github/scripts/gates.rb from reusable-lint.yml; do not edit.
config=.pre-commit-config.yaml
[[ -f .github/.pre-commit-config.yaml ]] && config=.github/.pre-commit-config.yaml
prek run --config "$config" --all-files --show-diff-on-failure
