# The verdict behind all_green (.github/workflows/reusable-all-green.yml): every
# job is held to what the plan asked of it, and nothing that cannot be read passes.
require "json"
require "open3"
require "tmpdir"
require "yaml"

ROOT = File.expand_path("../..", __dir__)
WORKFLOW = YAML.safe_load_file(File.join(ROOT, ".github/workflows/reusable-all-green.yml"))
JOB = WORKFLOW.dig("jobs", "verdict")
STEP = JOB.fetch("steps").first

def fail!(message) = raise(message)

# Workflow shape: it is handed the results, holds no permission and runs nothing but its one step.
inputs = (WORKFLOW["on"] || WORKFLOW[true]).dig("workflow_call", "inputs")
fail!("results must be a required string") unless inputs["results"].slice("type", "required") == { "type" => "string", "required" => true }
fail!("not-needed must default to nothing") unless inputs["not-needed"].slice("type", "default") == { "type" => "string", "default" => "" }
[WORKFLOW, JOB].each { |scope| fail!("the verdict must hold no permission") unless scope["permissions"] == { "contents" => "none" } }
fail!("the verdict needs a timeout") unless JOB["timeout-minutes"].is_a?(Integer)
fail!("the verdict must never be skipped or wait inside its workflow") if JOB.key?("if") || JOB.key?("needs")
fail!("the verdict must run its one step and no action") unless JOB["steps"].size == 1 && !STEP.key?("uses")
fail!("the step must read its inputs from the environment") unless
  STEP["env"] == { "RESULTS" => "${{ inputs.results }}", "NOT_NEEDED" => "${{ inputs.not-needed }}" } && !STEP["run"].include?("${{")
fail!("the step must run under bash, which GitHub starts with pipefail") unless STEP["shell"] == "bash"

# Runs the step as GitHub does; returns [passed, output, step summary].
def verdict(results, not_needed = "", path: nil)
  Dir.mktmpdir("all-green-") do |dir|
    summary = File.join(dir, "summary")
    env = { "RESULTS" => results.is_a?(String) ? results : JSON.generate(results), "NOT_NEEDED" => not_needed,
            "GITHUB_STEP_SUMMARY" => summary }
    env["PATH"] = path if path
    out, err, status = Open3.capture3(env, "/bin/bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", STEP.fetch("run"))
    [status.success?, out + err, File.exist?(summary) ? File.read(summary) : ""]
  end
end

def results(pairs) = pairs.to_h { |job, result| [job, { "result" => result, "outputs" => {} }] }

ran = results("changes" => "success", "lint" => "success", "docs" => "success", "go" => "success")
off = ran.merge(results("go" => "skipped"))

# What the plan asked for, done.
ok, out, summary = verdict(ran)
fail!("a run in which every job succeeded failed:\n#{out}") unless ok && !out.include?("::error")
fail!("the summary must list every job:\n#{summary}") unless %w[changes lint docs go].all? { |job| summary.include?("| `#{job}` | success | success |") }
ok, out, summary = verdict(off, "go")
fail!("a gate the plan said is not needed failed:\n#{out}") unless ok && summary.include?("| `go` | skipped | skipped |")
fail!("not-needed must take several jobs and any white space") unless
  verdict(ran.merge(results("lint" => "skipped", "go" => "skipped")), " lint\n\tgo ").first

# A skipped job nothing excused: the case that used to pass.
ok, out, = verdict(off)
fail!("a skipped gate passed with nothing said about it") if ok
fail!("the skipped job must be named:\n#{out}") unless out.include?("::error title=all_green::go was skipped, and nothing said it is not needed.")
fail!("the jobs that did succeed must still be listed:\n#{out}") unless out.include?("ok    lint: success")
fail!("a run in which every job was skipped passed") if verdict(results(%w[changes lint docs go].to_h { |job| [job, "skipped"] })).first

# A job the plan said is not needed has to have been skipped: anything else means the two disagree.
ok, out, = verdict(ran, "go")
fail!("a gate that ran although the plan said it is not needed passed") if ok
fail!("the disagreement must be named:\n#{out}") unless out.include?("go ended in success, but the plan said it is not needed.")

# Failure and cancellation, wherever they are.
%w[failure cancelled].each do |result|
  %w[changes lint docs go].each do |job|
    ok, out, = verdict(ran.merge(results(job => result)))
    fail!("#{job} #{result} passed") if ok
    fail!("#{job} #{result} must be named:\n#{out}") unless out.include?("::error title=all_green::#{job} ended in #{result}.")
  end
  fail!("an excused job that ended in #{result} passed") if verdict(ran.merge(results("go" => result)), "go").first
end
ok, out, = verdict(ran.merge(results("lint" => "failure", "go" => "skipped")))
fail!("every job that is wrong must be named:\n#{out}") unless !ok && out.scan("::error title=all_green::").size == 2

# Nothing that cannot be read passes.
unreadable = "::error title=all_green::The results of the jobs cannot be read"
{ "text that is no JSON" => "not JSON", "nothing at all" => "", "an empty list of jobs" => "{}", "a list" => "[]", "null" => "null",
  "a job with no result" => JSON.generate("go" => {}), "a job that is no object" => JSON.generate("go" => "success"),
  "a result that is no word" => JSON.generate(results("go" => "Success!")) }.each do |name, text|
  ok, out, = verdict(text)
  fail!("#{name} passed") if ok
  fail!("#{name} must be reported as unreadable:\n#{out}") unless out.include?(unreadable)
end
ok, out, = verdict(ran, "go deploy")
fail!("not-needed named a job the verdict does not wait for, and passed") if ok
fail!("the unknown job must be named:\n#{out}") unless out.include?("not-needed names a job the verdict does not wait for: deploy")
ok, out, = verdict(ran, "", path: "/nonexistent")
fail!("a runner without jq passed") if ok
fail!("a runner without jq must be reported as unreadable:\n#{out}") unless out.include?(unreadable)

# Job ids reach the log and the summary: one that is no job id never does.
hostile = "go\n::add-mask::x"
[[ran.merge(hostile => { "result" => "failure" }), ""], [ran, hostile], [ran.merge("go\n" => { "result" => "success" }), ""]].each do |jobs, not_needed|
  ok, out, summary = verdict(jobs, not_needed)
  commands = out.lines.select { |line| line.start_with?("::") }
  fail!("a job id that is none passed") if ok
  fail!("injected workflow command:\n#{out}") unless commands.size == 1 && commands.first.start_with?(unreadable) && summary.empty?
end
# In the stages all_green judges by itself: every one of them has to have succeeded, and one that was skipped has not.
%w[templates/ci.yml .github/workflows/ci.yml].each do |path|
  step = YAML.safe_load_file(File.join(ROOT, path)).dig("jobs", "all_green", "steps", 0)
  raise "#{path}: all_green reads the result of every job" unless step["env"] == { "RESULTS" => "${{ join(needs.*.result, ' ') }}" }
  { "success success" => true, "success skipped" => false, "failure skipped" => false, "success cancelled" => false }.each do |results, good|
    _, status = Open3.capture2e({ "RESULTS" => results }, "bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", step["run"])
    raise "#{path}: all_green with #{results}: #{status.success?}" unless status.success? == good
  end
end

puts "all green: ok"
