# shellcheck shell=bash
# Written by .github/scripts/gates.rb from reusable-container.yml; do not edit.
set -euo pipefail
config=()
[[ -f .github/.hadolint.yaml ]] && config=(--config .github/.hadolint.yaml)
status=0
while IFS= read -r dockerfile; do
  echo "== $dockerfile"
  hadolint "${config[@]}" "$dockerfile" || status=1
done < <(jq -r '.[]' <<< "$DOCKERFILES")
exit "$status"
