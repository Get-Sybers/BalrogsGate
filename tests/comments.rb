# The comment budget in the lint tier (reusable-lint.yml, `comments`): each file
# and the repository are held to a share of comment lines, judged from scc's
# per-file counts.
require "json"
require "open3"
require "tmpdir"
require "yaml"

ROOT = File.expand_path("..", __dir__)
WORKFLOW = YAML.safe_load_file(File.join(ROOT, ".github/workflows/reusable-lint.yml"))
JOB = WORKFLOW.dig("jobs", "comments")
STEPS = JOB.fetch("steps")
BUDGET = STEPS.find { |step| step["name"] == "Hold every file and the repository to the budget" }.fetch("run")

def fail!(message) = raise(message)

# Workflow shape: scc comes from the Go checksum database, and generated files are skipped.
inputs = (WORKFLOW["on"] || WORKFLOW[true]).dig("workflow_call", "inputs")
{ "comment-budget" => 40, "comment-budget-total" => 25, "comment-budget-min-lines" => 50 }.each do |name, default|
  fail!("#{name} must be a number defaulting to #{default}") unless inputs.dig(name, "type") == "number" && inputs.dig(name, "default") == default
end
fail!("comments: 0 must turn the budget off") unless JOB["if"] == "inputs.comment-budget > 0"
fail!("comments: must only read contents") unless JOB["permissions"] == { "contents" => "read" }
install = STEPS.find { |step| step["name"] == "Install scc" }
fail!("comments: install scc with go install at SCC_VERSION") unless install["run"].include?('go install "github.com/boyter/scc/v4@v$SCC_VERSION"')
fail!("comments: scc installation must allow automatic Go toolchains") unless install.dig("env", "GOTOOLCHAIN") == "auto"
kept = STEPS.find { |step| step["name"] == "Take up the scc of an earlier run" }
fail!("comments: another version must install scc anew") unless kept.dig("with", "key").end_with?("-${{ env.SCC_VERSION }}") && install["if"] == "steps.#{kept['id']}.outputs.cache-hit != 'true'"
fail!("comments: SCC_VERSION must be exact") unless WORKFLOW.dig("env", "SCC_VERSION").to_s.match?(/\A\d+\.\d+\.\d+\z/)
count = STEPS.find { |step| step["name"] == "Count comment and code lines" }.fetch("run")
fail!("comments: count every file, skipping generated and minified ones") unless count.include?("scc --by-file --format json") && count.include?("--no-min-gen")

def scc(files)
  files.group_by { |file| file.fetch(:language) }.map do |language, group|
    { "Name" => language,
      "Files" => group.map { |f| { "Location" => f.fetch(:path), "Code" => f.fetch(:code), "Comment" => f.fetch(:comment) } } }
  end
end

def budget(files, file: 40, total: 25, min_lines: 50)
  Dir.mktmpdir("comment-budget-") do |dir|
    File.write(File.join(dir, "scc.json"), JSON.generate(scc(files)))
    env = { "RUNNER_TEMP" => dir, "FILE_BUDGET" => file.to_s, "TOTAL_BUDGET" => total.to_s,
            "MIN_LINES" => min_lines.to_s, "GITHUB_STEP_SUMMARY" => File.join(dir, "summary") }
    out, err, status = Open3.capture3(env, "bash", "-e", "-o", "pipefail", "-c", BUDGET)
    fail!("budget step crashed: #{err}") unless err.empty?
    [status.success?, out]
  end
end

def code(path, code, comment = 0, language: "Go") = { path: path, language: language, code: code, comment: comment }

lean = [code("main.go", 900, 100), code("lib.py", 90, 10, language: "Python")]
ok, out = budget(lean)
fail!("a lean repository failed:\n#{out}") unless ok && !out.include?("::error")
fail!("the summary must report the share") unless out.include?("Comment budget: 10% of 2 files is comments (budget 25%); 0 file(s) over 40%")

# A file over its budget fails with an annotation on that file.
ok, out = budget(lean + [code("chatty.go", 33, 27)])
fail!("a file at 45% comments passed") if ok
fail!("missing annotation:\n#{out}") unless out.include?("::error file=chatty.go::chatty.go is 45% comments (27 comment and 33 code lines); the budget is 40%")

# Exactly on budget passes; the comparison is exact, not rounded.
fail!("a file exactly at 40% failed") unless budget(lean + [code("edge.go", 60, 40)]).first
fail!("a file just over 40% passed") if budget(lean + [code("edge.go", 1499, 1001)]).first

# Small files are not judged on their own but still count towards the total.
fail!("a short file was judged on its own") unless budget(lean + [code("doc.go", 2, 20)]).first
fail!("a short file must count towards the total") if budget([code("doc.go", 2, 20)]).first
fail!("min-lines must be configurable") if budget(lean + [code("doc.go", 2, 20)], min_lines: 10).first

# The repository total has its own budget.
padded = (1..4).map { |i| code("pkg#{i}.go", 70, 30) }
ok, out = budget(padded)
fail!("a 30% repository passed a 25% budget") if ok
fail!("missing repository annotation:\n#{out}") unless out.include?("::error::the repository is 30% comments; the budget is 25%")
fail!("the total budget must be configurable") unless budget(padded, total: 30).first

# Prose and data have no comments to budget and must not dilute the total.
prose = [code("README.md", 10_000, language: "Markdown"), code("data.json", 10_000, language: "JSON"),
         code("table.csv", 10_000, language: "CSV"), code("notes.txt", 10_000, language: "Plain Text")]
fail!("prose diluted the comment total") if budget(padded + prose).first

# Budgets are inputs: a looser per-file budget admits the chatty file.
fail!("the per-file budget must be configurable") unless budget(lean + [code("chatty.go", 33, 27)], file: 50).first

# File names are attacker-controlled in pull requests: they never become workflow commands.
hostile = "src/\n::add-mask::secret,a:b%c.go"
ok, out = budget(lean + [code(hostile, 30, 30)])
fail!("the hostile file was not reported") if ok
commands = out.lines.select { |line| line.start_with?("::") }
fail!("injected workflow command:\n#{out}") unless commands.size == 1 && commands.first.start_with?("::error file=src/%0A%3A%3Aadd-mask%3A%3Asecret%2Ca%3Ab%25c.go::")
fail!("the message must escape the name too:\n#{out}") unless commands.first.include?("::src/%0A::add-mask::secret,a:b%25c.go is 50% comments")

# An empty repository has nothing to budget.
fail!("an empty repository failed") unless budget([]).first
puts "comments: ok"
