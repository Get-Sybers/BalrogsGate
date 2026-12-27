# shellcheck shell=bash
# Written by .github/scripts/gates.rb from reusable-lint.yml; do not edit.
scc --by-file --format json --no-cocomo --no-min-gen . > "$RUNNER_TEMP/scc.json"
set -euo pipefail
report="$RUNNER_TEMP/comment-budget.json"
# Prose and data formats have no comments to budget; counting them would dilute the total.
jq --argjson file_max "$FILE_BUDGET" --argjson min_lines "$MIN_LINES" '
  def share: if .code + .comment == 0 then 0 else (1000 * .comment / (.code + .comment) | floor) / 10 end;
  def over($max): 100 * .comment > $max * (.code + .comment);
  [.[] | .Name as $language
   | select($language | IN("Markdown", "AsciiDoc", "ReStructuredText", "Org", "Textile", "TeX",
                           "Plain Text", "License", "CSV", "JSON", "JSONL", "SVG") | not)
   | .Files[] | {path: .Location, language: $language, code: .Code, comment: .Comment}
   | . + {share: share}] as $files
  | {files: ($files | length),
     code: ($files | map(.code) | add // 0),
     comment: ($files | map(.comment) | add // 0),
     over: ($files | map(select(.code + .comment >= $min_lines and over($file_max))) | sort_by(-.share, .path))}
  | . + {share: share}' "$RUNNER_TEMP/scc.json" > "$report"
# File names come from the change under test: escape them before they reach a workflow command.
jq -r --argjson file_max "$FILE_BUDGET" '
  def property: gsub("%"; "%25") | gsub("\r"; "%0D") | gsub("\n"; "%0A") | gsub(":"; "%3A") | gsub(","; "%2C");
  def data: gsub("%"; "%25") | gsub("\r"; "%0D") | gsub("\n"; "%0A");
  .over[] | "::error file=\(.path | property)::\(.path | data) is \(.share)% comments (\(.comment) comment and \(.code) code lines); the budget is \($file_max)%"
' "$report"
over="$(jq '.over | length' "$report")"
printf 'Comment budget: %s%% of %s files is comments (budget %s%%); %s file(s) over %s%%\n' \
  "$(jq -r .share "$report")" "$(jq -r .files "$report")" "$TOTAL_BUDGET" "$over" "$FILE_BUDGET" \
  | tee -a "${GITHUB_STEP_SUMMARY:-/dev/null}"
status=0
(( over == 0 )) || status=1
if jq -e --argjson total_max "$TOTAL_BUDGET" '100 * .comment > $total_max * (.code + .comment)' "$report" > /dev/null; then
  echo "::error::the repository is $(jq -r .share "$report")% comments; the budget is ${TOTAL_BUDGET}%"
  status=1
fi
exit "$status"
