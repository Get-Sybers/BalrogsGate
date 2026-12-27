# shellcheck shell=bash
# Written by .github/scripts/gates.rb from reusable-go.yml; do not edit.
config=()
for file in .golangci.yml .golangci.yaml .golangci.toml .golangci.json; do
  if [[ -f "$GITHUB_WORKSPACE/.github/$file" ]]; then config=(--config "$GITHUB_WORKSPACE/.github/$file"); break; fi
done
golangci-lint config verify "${config[@]}"
golangci-lint run "${config[@]}" ./...
# What lies behind a build tag is seen only with that tag.
read -r -a sets <<< "$TAGS"
for set in "${sets[@]}"; do
  echo "With the build tags $set:"
  golangci-lint run "${config[@]}" --build-tags "$set" ./...
done
