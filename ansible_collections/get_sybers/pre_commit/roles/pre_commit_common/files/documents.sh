# shellcheck shell=bash disable=SC2154
# The role hands it the variables that it reads and does not set.
# Written by .github/scripts/gates.rb from reusable-docs.yml; do not edit.
set -euo pipefail
# File names come from the change under test: escape them before they reach a workflow command.
escaped() {
  local text="${1//'%'/%25}"
  text="${text//$'\r'/%0D}"
  printf '%s' "${text//$'\n'/%0A}"
}
status=0
wrong() {
  local file
  file="$(escaped "$1")"
  file="${file//:/%3A}"
  echo "::error file=${file//,/%2C},line=$2,title=Documents::$(escaped "$3")"
  status=1
}
# Where the documents hold a text as a whole word: each place as a file, a null byte and a line.
places() {
  local text
  text="$(printf '%s' "$2" | sed 's/[][\\.*^$+?(){}|]/\\&/g')"
  grep -HnoZE -- "$1$text(\$|[^A-Za-z0-9_-])" "${documents[@]}" || true
}
foreign() { [[ "/$1" =~ /(testdata|vendor|third_party|node_modules)/ ]]; }
declare -A here=() folders=()
documents=()
while IFS= read -r -d '' file; do
  if foreign "$file"; then continue; fi
  here[$file]=1
  folder="$file"
  while [[ "$folder" == */* ]]; do
    folder="${folder%/*}"
    folders[$folder]=1
  done
  case "${file##*/}" in
    CHANGELOG*) ;; # It tells of what was there.
    *.md | *.markdown | *.rst | *.adoc | mkdocs.yml) documents+=("$file") ;;
    *) ;;
  esac
done < <(git ls-files -z)
if ((${#documents[@]} == 0)); then
  echo "There is no document here."
  exit 0
fi

# What a reader has to be told of, by the files it is managed with: the kind, and its file or folder.
declare -A told=()
for path in "${!here[@]}" "${!folders[@]}"; do
  parent="${path%/*}"
  case "$path" in
    .github/workflows/*.yml | .github/workflows/*.yaml)
      if grep -qE '^ {1,4}(- )?workflow_call(:|$)|^"?on"?:.*workflow_call' -- "$path"; then told[$path]="reusable workflow"; fi ;;
    docs/*/*) ;;
    docs/README.* | docs/index.*) ;;
    docs/*.md | docs/*.rst | docs/*.adoc) told[$path]="page" ;;
    roles/* | */roles/*)
      root="${path%roles/*}"
      if [[ "${parent##*/}" == roles && -n "${folders[$path]:-}" && -n "${here[${root}galaxy.yml]:-}" ]]; then told[$path]="role"; fi ;;
    cmd/* | */cmd/*)
      root="${path%cmd/*}"
      if [[ "${parent##*/}" == cmd && -n "${folders[$path]:-}" && -n "${here[${root}go.mod]:-}" ]]; then told[$path]="command"; fi ;;
    *) ;;
  esac
done
while IFS= read -r path; do
  [[ -n "$path" ]] || continue
  found=false
  # Its own document does not count: nobody finds that without its name.
  while IFS= read -r -d '' document && IFS= read -r _; do
    if [[ "$document" != "$path" && "$document" != "$path"/* ]]; then found=true; fi
  done < <(places '(^|[^A-Za-z0-9_-])' "${path##*/}")
  if ! "$found"; then wrong "$path" 1 "No document names the ${told[$path]} ${path##*/}."; fi
done < <(printf '%s\n' "${!told[@]}" | sort)

# What a pull request takes away or renames, and a document names all the same.
if [[ "$EVENT" == pull_request ]]; then
  git diff --name-only --no-renames --diff-filter=D -z HEAD^1 HEAD > "$RUNNER_TEMP/gone"
  declare -A gone=() names=()
  for path in "${!here[@]}" "${!folders[@]}"; do
    name="${path##*/}"
    names[$name]=1
    if [[ -n "${name%%.*}" ]]; then names[${name%%.*}]=1; fi
  done
  while IFS= read -r -d '' path; do
    if foreign "$path"; then continue; fi
    # A role or a command that is gone is one thing, and not each of its files.
    if [[ "$path" =~ ^(.*/)?(roles|cmd)/([^/]+)/ ]]; then
      root="${BASH_REMATCH[1]}"
      folder="$root${BASH_REMATCH[2]}/${BASH_REMATCH[3]}"
      beside=galaxy.yml
      if [[ "${BASH_REMATCH[2]}" == cmd ]]; then beside=go.mod; fi
      if [[ -z "${folders[$folder]:-}" ]] && git cat-file -e "HEAD^1:$root$beside" 2> /dev/null; then path="$folder"; fi
    fi
    gone[$path]=1
  done < "$RUNNER_TEMP/gone"
  while IFS= read -r path; do
    [[ -n "$path" ]] || continue
    name="${path##*/}"
    declare -A said=()
    while IFS= read -r -d '' document && IFS= read -r place; do
      line="${place%%:*}"
      if [[ -n "${said[$document:$line]:-}" ]]; then continue; fi
      said[$document:$line]=1
      wrong "$document" "$line" "This names $path, which the pull request takes away."
    done < <(
      places '(^|[^A-Za-z0-9_./-]|\.\.?/)' "$path"
      # A name alone says enough when nothing else here has it and it is no plain word.
      if [[ "$path" == */* && -z "${names[$name]:-}" && "$name" == ?*[._-]?* ]]; then places '(^|[^A-Za-z0-9_-])' "$name"; fi
    )
  done < <(printf '%s\n' "${!gone[@]}" | sort)
fi
echo "${#documents[@]} documents were held to ${#told[@]} things that they have to name."
exit "$status"
