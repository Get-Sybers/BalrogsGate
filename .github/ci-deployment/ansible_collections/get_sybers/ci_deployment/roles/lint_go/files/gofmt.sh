# shellcheck shell=bash
# Written by .github/scripts/gates.rb from reusable-go.yml; do not edit.
unformatted="$(git ls-files -z -- '*.go' ':(exclude,glob)**/testdata/**' ':(exclude,glob)**/vendor/**' | xargs -0 -r gofmt -l)"
if [[ -n "$unformatted" ]]; then
  echo "::error::gofmt needed (run: gofmt -w on these files)"
  printf '%s\n' "$unformatted"
  exit 1
fi
