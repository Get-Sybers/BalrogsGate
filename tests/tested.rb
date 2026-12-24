# The check `every changed file is tested` (.github/workflows/reusable-tested.yml):
# it fails on the plan's list of changed files that no CI job runs, names each
# one, and passes nothing it cannot read.
require "json"
require "open3"
require "tmpdir"
require "yaml"

ROOT = File.expand_path("..", __dir__)
WORKFLOW = YAML.safe_load_file(File.join(ROOT, ".github/workflows/reusable-tested.yml"))
JOB = WORKFLOW.dig("jobs", "tested")
STEP = JOB.fetch("steps").first

def fail!(message) = raise(message)

inputs = (WORKFLOW["on"] || WORKFLOW[true]).dig("workflow_call", "inputs")
fail!("untested must be a required string") unless inputs["untested"].slice("type", "required") == { "type" => "string", "required" => true }
[WORKFLOW, JOB].each { |scope| fail!("the check must hold no permission") unless scope["permissions"] == { "contents" => "none" } }
fail!("the check must have a plain name: it is listed on every pull request") unless JOB["name"] == "Every changed file is tested"
fail!("the check must run its one step and no action") unless JOB["steps"].size == 1 && !STEP.key?("uses") && !STEP["run"].include?("${{")
fail!("the step must read the list from the environment") unless STEP["env"] == { "UNTESTED" => "${{ inputs.untested }}" }

# Runs the step as GitHub does; returns [passed, output, step summary].
def tested(untested, path: nil)
  Dir.mktmpdir("tested-") do |dir|
    summary = File.join(dir, "summary")
    env = { "UNTESTED" => untested.is_a?(String) ? untested : JSON.generate(untested), "GITHUB_STEP_SUMMARY" => summary }
    env["PATH"] = path if path
    out, err, status = Open3.capture3(env, "/bin/bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", STEP.fetch("run"))
    [status.success?, out + err, File.exist?(summary) ? File.read(summary) : ""]
  end
end

ok, out, summary = tested([])
fail!("a change in which every file is run failed:\n#{out}") unless ok && !out.include?("::error")
fail!("the summary must say so:\n#{summary}") unless summary.include?("A CI job runs for every changed file that can be run.")

listed = [{ "path" => "playbooks/deploy.yml", "why" => "a play that needs a live node" },
          { "path" => ".github/workflows/release.yml", "why" => "it starts on push and not on a pull request" }]
ok, out, summary = tested(listed)
fail!("a change with files no CI job runs passed") if ok
listed.each do |item|
  fail!("#{item['path']} must be named with its reason:\n#{out}") unless
    out.include?("::error file=#{item['path']},title=Not run by CI::#{item['path']}: #{item['why']}")
  fail!("#{item['path']} must be in the summary:\n#{summary}") unless summary.include?("| `#{item['path']}` | #{item['why']} |")
end
fail!("the count and what to do about it must be said:\n#{out}") unless
  out.include?("2 changed file(s) that no CI job runs.") && out.include?("say in the pull request how they were proven") &&
  summary.include?("**2 changed file(s) that no CI job runs.**")

# Nothing that cannot be read passes.
unreadable = "::error::The plan did not say which changed files no CI job runs"
{ "nothing at all" => "", "text that is no JSON" => "not JSON", "null" => "null", "an object" => "{}", "a list of names" => '["a"]',
  "a file with no reason" => '[{"path":"a"}]', "a reason that is no text" => '[{"path":"a","why":1}]' }.each do |name, text|
  ok, out, = tested(text)
  fail!("#{name} passed") if ok
  fail!("#{name} must be reported as unreadable:\n#{out}") unless out.include?(unreadable)
end
ok, out, = tested([], path: "/nonexistent")
fail!("a runner without jq passed") if ok || !out.include?(unreadable)

# File names and reasons come from the change under test: none becomes a workflow command or breaks the table.
hostile = [{ "path" => "src/\n::add-mask::secret,a:b%c|d`e.go", "why" => "why\n::warning::x|y" }]
ok, out, summary = tested(hostile)
commands = out.lines.select { |line| line.start_with?("::") }
fail!("the hostile file was not reported") if ok
fail!("injected workflow command:\n#{out}") unless
  commands.size == 1 && commands.first.start_with?("::error file=src/%0A%3A%3Aadd-mask%3A%3Asecret%2Ca%3Ab%25c|d`e.go,title=Not run by CI::src/%0A::add-mask::secret,a:b%25c|d`e.go: why%0A::warning::x|y")
fail!("a hostile name must stay inside its row of the table:\n#{summary}") unless
  summary.lines.count { |line| line.start_with?("| ") } == 3 && summary.include?("| `src/ ::add-mask::secret,a:b%c\\|d'e.go` | why ::warning::x\\|y |")
puts "tested: ok"
# SCRATCH: one more line in a file the test job runs.
