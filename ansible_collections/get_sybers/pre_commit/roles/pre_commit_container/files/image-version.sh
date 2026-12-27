# shellcheck shell=bash disable=SC2154
# The role hands it the variables that it reads and does not set.
# Written by .github/scripts/gates.rb from reusable-image-version.yml; do not edit.
set -euo pipefail
if [[ ! "$VERSION_ARG" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]]; then
  echo "::error::version-arg has to be the name of a build argument"
  exit 1
fi
# File names come from the change under test: escape them before they reach a workflow command.
property() {
  local text=$1
  text="${text//'%'/%25}"
  text="${text//$'\r'/%0D}"
  text="${text//$'\n'/%0A}"
  text="${text//:/%3A}"
  printf '%s' "${text//,/%2C}"
}
status=0
bad() {
  echo "::error file=$(property "$1"),title=Image version::$2"
  status=1
}
# The version a Dockerfile holds in a commit, or nothing. An empty
# default is nothing too: whoever builds that image hands its version
# in, as a test does with a stand-in.
version() {
  local text value
  text="$(git show "$1:$2" 2> /dev/null)" || return 0
  value="$(sed -nE "/^ARG $VERSION_ARG=/{s///p;q}" <<< "$text")"
  if [[ "$value" != '""' && "$value" != "''" ]]; then printf '%s' "$value"; fi
}
changed=()
if [[ "$EVENT" == pull_request ]]; then
  # Through a file, so that a comparison that fails stops the check.
  git diff --name-only --no-renames -z HEAD^1 HEAD > "$RUNNER_TEMP/changed"
  mapfile -d '' -t changed < "$RUNNER_TEMP/changed"
fi
is_changed() {
  local path
  for path in "${changed[@]}"; do [[ "$path" == "$1" ]] && return 0; done
  return 1
}
held=0
while IFS= read -r -d '' file; do
  case "${file##*/}" in
    Dockerfile | Dockerfile.* | *.Dockerfile | Containerfile | Containerfile.* | *.Containerfile) ;;
    *) continue ;;
  esac
  new="$(version HEAD "$file")"
  old=""
  if is_changed "$file"; then old="$(version HEAD^1 "$file")"; fi
  if [[ -z "$new" ]]; then
    # A Dockerfile without the argument is no image with a version of its own.
    if [[ -n "$old" ]]; then bad "$file" "This Dockerfile held its version as 'ARG $VERSION_ARG=$old' and no longer does."; fi
    continue
  fi
  held=$((held + 1))
  if [[ ! "$new" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    bad "$file" "$VERSION_ARG has to read vX.Y.Z."
  elif [[ -z "$old" ]]; then
    printf '%s: %s\n' "$file" "$new"
  elif [[ "$new" == "$old" ]]; then
    bad "$file" "This Dockerfile changed and $VERSION_ARG stayed $old. Raise it: a changed image is a new version."
  elif [[ "$(printf '%s\n' "$old" "$new" | sort -V | tail -n 1)" != "$new" ]]; then
    bad "$file" "$VERSION_ARG went backwards, from $old to $new."
  else
    printf '%s: raised from %s to %s\n' "$file" "$old" "$new"
  fi
done < <(git ls-files -z)
if (( held == 0 )); then
  echo "::error::No Dockerfile of this repository holds 'ARG $VERSION_ARG=vX.Y.Z', so there is nothing this check could hold to its version."
  status=1
fi
exit "$status"
