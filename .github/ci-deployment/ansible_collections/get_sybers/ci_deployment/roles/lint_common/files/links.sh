# shellcheck shell=bash
# Written by .github/scripts/gates.rb from reusable-docs.yml; do not edit.
config=()
[[ -f .github/lychee.toml ]] && config=(--config .github/lychee.toml)
lychee --offline --include-fragments --no-progress "${config[@]}" .
