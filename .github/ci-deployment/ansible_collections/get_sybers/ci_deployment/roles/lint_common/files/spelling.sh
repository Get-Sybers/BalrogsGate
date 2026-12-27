# shellcheck shell=bash
# Written by .github/scripts/gates.rb from reusable-docs.yml; do not edit.
config=()
for file in .github/_typos.toml .github/.typos.toml .github/typos.toml; do
  if [[ -f "$file" ]]; then config=(--config "$file"); break; fi
done
git ls-files -z -- '*.md' '*.markdown' '*.rst' '*.adoc' \
  | xargs -0 -r typos --format brief --force-exclude "${config[@]}" --
