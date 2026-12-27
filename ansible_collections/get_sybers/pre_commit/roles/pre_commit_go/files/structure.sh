# shellcheck shell=bash disable=SC2154
# The role hands it the variables that it reads and does not set.
# Written by .github/scripts/gates.rb from reusable-go.yml; do not edit.
set -euo pipefail
status=0
# go.mod and file names come from the change under test: escape them before they reach a workflow command.
data() {
  local text=$1
  text="${text//'%'/%25}"
  text="${text//$'\r'/%0D}"
  printf '%s' "${text//$'\n'/%0A}"
}
bad() {
  echo "::error title=Go structure::$(data "$1")"
  status=1
}
backlog() { printf 'Backlog, which fails nothing: %s\n' "$1" | tee -a "${GITHUB_STEP_SUMMARY:-/dev/null}"; }
# Test data and other people's code are not held to these rules.
tracked() { git ls-files -z -- "$@" ':(exclude,glob)**/testdata/**' ':(exclude,glob)**/vendor/**' ':(exclude,glob)**/third_party/**'; }
go_files() { tracked '*.go'; }
mod="$(go mod edit -json)"

# A directory keeps its own case: only the repository's name may be in lower case.
want="github.com/$GITHUB_REPOSITORY"
lower="${want,,}"
if [[ "$MODULE" != "." ]]; then
  want="$want/$MODULE"
  lower="$lower/$MODULE"
fi
path="$(jq -r '.Module.Path // ""' <<< "$mod")"
# From the second major version on, Go wants that version at the end of the path.
plain="$path"
if [[ "$path" =~ ^(.+)/v([2-9]|[1-9][0-9]+)$ ]]; then plain="${BASH_REMATCH[1]}"; fi
if [[ "$path" != "$want" && "$path" != "$lower" && "$plain" != "$want" && "$plain" != "$lower" ]]; then
  bad "go.mod names the module $path, and it has to be $want: the repository's own name, as GitHub has it or all in lower case, with the major version at the end from /v2 on"
fi

if jq -e '[.Replace[]? | .New.Path | select(test("^(\\.|/|[A-Za-z]:\\\\)"))] | length > 0' <<< "$mod" > /dev/null; then
  bad "go.mod has a replace that points at a directory: that is a workspace convenience and is never committed"
fi
if jq -e '[(.Replace[]? | select(.New.Version)), .Exclude[]?] | length > 0' <<< "$mod" > /dev/null; then
  bad "go.mod has a replace or an exclude: they count in this module alone, so whoever requires it builds with other versions, and go install refuses its commands"
fi
# Go writes a commit that has no tag as <version>-<time>-<commit>.
untagged="$(jq -r --arg owner "github.com/${GITHUB_REPOSITORY%%/*}/" '[.Require[]?
  | select(.Path | ascii_downcase | startswith($owner | ascii_downcase))
  | select(.Version | test("[-.][0-9]{14}-[0-9a-f]{12}$")) | .Path] | join(" ")' <<< "$mod")"
if [[ -n "$untagged" ]]; then
  bad "go.mod requires a commit of our own that is no release ($untagged): a branch and its commits can be gone tomorrow, so release it first"
fi

libraries="$(jq -r '[.Require[]? | select(.Indirect != true) | .Path
  | select(test("^(github\\.com/stretchr/testify|github\\.com/onsi/gomega|github\\.com/onsi/ginkgo|gotest\\.tools|github\\.com/alecthomas/assert|github\\.com/matryer/is)(/|$)"))]
  | join(" ")' <<< "$mod")"
if [[ -n "$libraries" ]]; then
  bad "a third-party assertion library is required directly ($libraries): tests compare got and want with the standard testing package"
fi

getters="$(go_files | xargs -0 -r grep -HnE '^func (\([^)]*\) )?Get[A-Z]' | grep -v '_test\.go:' || true)"
if [[ -n "$getters" && "$GET_ACCESSORS" != "true" ]]; then
  bad "exported Get names: a name states the verb of the work, such as Read, Load, Check, List or Run"
  printf '%s\n' "$getters"
fi

# Modules with the same dependencies have the same go.sum, and each needs its own.
# The checksum of an empty file: empty files are not copies of each other.
empty=e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855
copies="$(tracked ':(exclude,glob)**/go.sum' | xargs -0 -r sha256sum | awk -v empty="$empty" '
  $1 != empty { count[$1]++; files[$1] = files[$1] "  " substr($0, 67) }
  END { for (sum in count) if (count[sum] > 1) print files[sum] }' | sort)"
if [[ -n "$copies" ]]; then
  bad "byte-identical files in two places: each has one home and is imported or linked from there"
  printf '%s\n' "$copies"
fi

stray=()
while IFS= read -r file; do
  dir="$(dirname "$file")"
  case "$dir" in
    . | cmd/* | */cmd/*) continue ;;
    *) ;;
  esac
  [[ -f "$dir/go.mod" ]] || stray+=("$file")
done < <(go_files | xargs -0 -r grep -lE '^package main$' | grep -v '_test\.go$' || true)
if (( ${#stray[@]} > 0 )); then
  backlog "package main outside cmd/<name>/ and the module root: ${stray[*]}"
fi
untested="$(go list -f '{{if and (ne .Name "main") (not .TestGoFiles) (not .XTestGoFiles)}}{{.ImportPath}}{{end}}' ./... | xargs)"
[[ -z "$untested" ]] || backlog "packages without tests: $untested"
exit "$status"
