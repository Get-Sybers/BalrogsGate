# codeql.yml looks at every language that BalrogsGate is written in, stops a change for one finding, and keeps apart what has the
# files and what may write.
require "json"
require "open3"
require "tmpdir"
require "yaml"

ROOT = File.expand_path("../..", __dir__)
FLOW = YAML.safe_load_file(File.join(ROOT, ".github/workflows/codeql.yml"))
JOBS = FLOW.fetch("jobs")
def fail!(message) = raise(message)
def uses(job, action) = JOBS.dig(job, "steps").select { |step| step["uses"].to_s.start_with?("#{action}@") }

fail!("it is called, or starts on its schedule and by hand") unless (FLOW["on"] || FLOW[true]).keys == %w[workflow_call schedule workflow_dispatch]
fail!("its jobs are #{JOBS.keys}") unless JOBS.keys == %w[analyse report]
fail!("what analyses may only read") unless JOBS.dig("analyse", "permissions") == { "contents" => "read", "security-events" => "read" }
fail!("what reports may write its report, and has none of the files") unless JOBS.dig("report", "permissions") == { "contents" => "read", "security-events" => "write" } &&
  JOBS.dig("report", "steps").none? { |step| step["run"] || step["uses"].start_with?("actions/checkout@") }
fail!("what was found is reported too, and a fork cannot report") unless JOBS.dig("report", "if") == "${{ !cancelled() && github.event.pull_request.head.repo.fork != true }}"

languages = JOBS.dig("analyse", "strategy", "matrix", "include").map { |entry| entry["language"] }
fail!("one language stops the others") unless JOBS.dig("analyse", "strategy", "fail-fast") == false
# Test data is written to be wrong, and Go is here as test data alone. What is below third_party/ names a program of somebody else.
KNOWN = { ".rb" => "ruby", ".py" => "python", ".go" => "go", ".js" => "javascript-typescript", ".ts" => "javascript-typescript", ".swift" => "swift", ".java" => "java-kotlin", ".kt" => "java-kotlin",
          ".cs" => "csharp", ".c" => "c-cpp", ".cpp" => "c-cpp", ".rs" => "rust" }.freeze
tracked = Dir.chdir(ROOT) { IO.popen(%w[git ls-files], &:read) }.lines(chomp: true).grep_v(%r{(?:\A|/)(?:testdata|third_party)/|\Atests/gomodule/|\Atests/collections/})
missing = tracked.filter_map { |path| KNOWN[File.extname(path)] }.uniq - languages
fail!("nothing looks at #{missing}") unless missing.empty? && languages.include?("actions")

init, = uses("analyse", "github/codeql-action/init")
fail!("the extended rules, and nothing is built") unless init["with"].slice("queries", "build-mode") == { "queries" => "security-extended", "build-mode" => "none" }
fail!("one rule is left out, and no more") unless YAML.safe_load(init.dig("with", "config")) == { "query-filters" => [{ "exclude" => { "id" => "actions/untrusted-checkout/medium" } }] }
analyse, = uses("analyse", "github/codeql-action/analyze")
fail!("the job with the files must not report") unless analyse.dig("with", "upload") == "never"
reported = uses("report", "github/codeql-action/upload-sarif").to_h { |step| [step.dig("with", "sarif_file"), step.dig("with", "category")] }
fail!("every language is reported under its own name: #{reported}") unless reported == languages.to_h { |language| ["${{ runner.temp }}/codeql/codeql-#{language}.sarif", "/language:#{language}"] } &&
  analyse.dig("with", "category") == "/language:${{ matrix.language }}"

# The judgement: any finding stops the change, and an analysis that knew no rules is no clean one.
JUDGE = JOBS.dig("analyse", "steps").last
fail!("the result is kept before it is judged") unless JUDGE["name"] == "Nothing was found" && !JUDGE.key?("if")
def judge(results, rules: 12)
  Dir.mktmpdir("codeql-") do |dir|
    sarif = { "runs" => [{ "tool" => { "driver" => { "rules" => [] }, "extensions" => [{ "rules" => Array.new(rules) { |number| { "id" => "r#{number}" } } }] }, "results" => results }] }
    File.write(File.join(dir, "codeql-ruby.sarif"), JSON.generate(sarif))
    out, status = Open3.capture2e({ "RUNNER_TEMP" => dir, "LANGUAGE" => "ruby" }, "bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", JUDGE["run"])
    [status.success?, out]
  end
end
finding = ->(message, place) { { "ruleId" => "rb/x", "message" => { "text" => message }, "locations" => place } }
at = [{ "physicalLocation" => { "artifactLocation" => { "uri" => "a.rb" }, "region" => { "startLine" => 7 } } }]
ok, out = judge([])
fail!("a clean result is refused: #{out}") unless ok && out.include?("12 rules for ruby, and found nothing")
ok, out = judge([finding.call("this is bad\nmore", at), finding.call("and this", [])])
fail!("findings pass, or are not told: #{out}") if ok || !out.include?("::error file=a.rb,line=7,title=rb/x::this is bad\n") || !out.include?("::and this")
ok, out = judge([], rules: 3)
fail!("an analysis without rules passes: #{out}") if ok || !out.include?("knew 3 rules")
puts "codeql: ok"
