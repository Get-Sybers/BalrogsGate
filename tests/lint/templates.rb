# A caller template holds no logic of its own: triggers, an order, and calls. What breaks one is a call that no
# longer fits the workflow it names, and GitHub then starts no job at all and says so to nobody but the caller.
# This holds every call, in the templates and in BalrogsGate's own workflows, to what GitHub checks before a run
# starts: the workflow is there and may be called, each input is one it takes and of its type, each required
# input and secret is given, each output read is one it has, and the call grants every permission that a job
# of the workflow asks for, whether or not that job will run.
require "yaml"

ROOT = File.expand_path("../..", __dir__)
LEVEL = { "none" => 0, "read" => 1, "write" => 2 }.freeze
# BalrogsGate calls workflows that are its own alone: a release its CI and what only a release needs, and the CI CodeQL.
CALL = %r{\A(?:(?:\./|Get-Sybers/BalrogsGate/)\.github/workflows/(?=reusable-)|\./\.github/workflows/(?=(?:ci|codeql|release-checks)\.yml\z))([a-z0-9-]+\.yml)(?:@REPLACE_WITH_BALROGSGATE_VERSION)?\z}

def load(path) = YAML.safe_load_file(File.join(ROOT, path))
# GitHub reads `permissions: {}` as nothing granted; no key at all is no statement.
def granted(scope) = scope.key?("permissions") ? (scope["permissions"] || {}) : nil

# Every way in which the calls of one workflow do not fit, in words.
def misfits(caller_workflow, called)
  problems = []
  jobs = caller_workflow.fetch("jobs")
  jobs.each do |id, job|
    next unless job["uses"]
    name = job["uses"][CALL, 1] or next problems << "#{id}: calls #{job['uses']}, which is no workflow of BalrogsGate"
    workflow = called.call(name) or next problems << "#{id}: calls #{name}, which is not there"
    interface = (workflow["on"] || workflow[true])
    interface = interface.is_a?(Hash) && interface.key?("workflow_call") ? (interface["workflow_call"] || {}) : (next problems << "#{id}: #{name} cannot be called")
    inputs, given = interface["inputs"] || {}, job["with"] || {}
    (given.keys - inputs.keys).each { |key| problems << "#{id}: #{name} takes no input #{key}" }
    inputs.each { |key, input| problems << "#{id}: #{name} needs the input #{key}" if input["required"] && !given.key?(key) }
    given.each do |key, value|
      type = inputs.dig(key, "type") or next
      next if value.is_a?(String) && value.include?("${{")
      fits = { "boolean" => [true, false].include?(value), "number" => value.is_a?(Numeric), "string" => value.is_a?(String) }.fetch(type)
      problems << "#{id}: #{name} takes the input #{key} as a #{type}, not #{value.inspect}" unless fits
    end
    secrets, passed = interface["secrets"] || {}, job["secrets"] || {}
    problems << "#{id}: secrets are passed by name, never inherited" if passed == "inherit"
    if passed.is_a?(Hash)
      (passed.keys - secrets.keys).each { |key| problems << "#{id}: #{name} takes no secret #{key}" }
      secrets.each { |key, secret| problems << "#{id}: #{name} needs the secret #{key}" if secret && secret["required"] && !passed.key?(key) }
    end
    # A reusable workflow that names no permission at all hands on what its own caller grants.
    on = caller_workflow["on"] || caller_workflow[true]
    next if !granted(job) && !granted(caller_workflow) && on.is_a?(Hash) && on.keys == ["workflow_call"]
    grant = granted(job) || granted(caller_workflow) or next problems << "#{id}: grants no permission in so many words"
    workflow.fetch("jobs").each do |inner, inner_job|
      asked = granted(inner_job) || granted(workflow) or next # inherits the caller's grant
      asked.each do |scope, level|
        problems << "#{id}: #{name}'s job #{inner} asks for #{scope}: #{level}, and the call does not grant it" if LEVEL.fetch(level) > LEVEL.fetch(grant[scope] || "none")
      end
    end
  end
  # Outputs that a condition, an input or another job reads.
  YAML.dump(jobs).scan(/needs\.([A-Za-z0-9_-]+)\.outputs\.([A-Za-z0-9_-]+)/).uniq.each do |id, output|
    job = jobs[id] or next problems << "an output of #{id} is read, and there is no such job"
    next unless job["uses"] && (name = job["uses"][CALL, 1])
    interface = called.call(name)&.then { |workflow| workflow["on"] || workflow[true] }
    problems << "#{id}: #{name} has no output #{output}" unless interface.is_a?(Hash) && interface.dig("workflow_call", "outputs", output)
  end
  problems
end

real = ->(name) { (path = File.join(ROOT, ".github/workflows", name)) && File.exist?(path) ? YAML.safe_load_file(path) : nil }
# A template that calls a workflow of its own repository means the one that is copied from the template of that name.
copied = ->(name) { name.start_with?("reusable-") ? real.call(name) : (path = File.join(ROOT, "templates", name)) && File.exist?(path) ? YAML.safe_load_file(path) : nil }
files = Dir[File.join(ROOT, "templates/*.yml")].map { |path| path.delete_prefix("#{ROOT}/") }
raise "no templates" if files.empty?
own = Dir[File.join(ROOT, ".github/workflows/*.yml")].map { |path| path.delete_prefix("#{ROOT}/") }
calls = 0
(files + own).each do |path|
  workflow = load(path)
  calls += workflow.fetch("jobs").count { |_, job| job["uses"] }
  problems = misfits(workflow, path.start_with?("templates/") ? copied : real)
  raise "#{path}:\n  #{problems.join("\n  ")}" unless problems.empty?
end
raise "only #{calls} calls were looked at" if calls < 30

# The check itself has to see each of these.
CALLED = {
  "reusable-x.yml" => { "on" => { "workflow_call" => { "inputs" => { "target" => { "type" => "string", "required" => true }, "push" => { "type" => "boolean" }, "minutes" => { "type" => "number" } },
                                                       "secrets" => { "TOKEN" => { "required" => true } }, "outputs" => { "run" => { "value" => "x" } } } },
                        "permissions" => { "contents" => "none" },
                        "jobs" => { "gate" => { "permissions" => { "contents" => "read" } }, "publish" => { "if" => "inputs.push", "permissions" => { "packages" => "write" } } } },
  "reusable-closed.yml" => { "on" => { "push" => nil }, "jobs" => {} }
}.freeze
fake = ->(name) { CALLED[name] }
GOOD = { "uses" => "./.github/workflows/reusable-x.yml", "permissions" => { "contents" => "read", "packages" => "write" },
         "with" => { "target" => "a", "push" => false, "minutes" => "${{ 5 }}" }, "secrets" => { "TOKEN" => "${{ secrets.TOKEN }}" } }.freeze
fits = ->(job, others = {}) { misfits({ "jobs" => { "x" => job }.merge(others) }, fake) }
raise "a call that fits was refused: #{fits.call(GOOD)}" unless fits.call(GOOD, { "y" => { "needs" => "x", "if" => "needs.x.outputs.run != 'false'" } }).empty?
{
  "another repository's workflow" => [GOOD.merge("uses" => "Other/Repo/.github/workflows/reusable-x.yml@v1"), "is no workflow of BalrogsGate"],
  "a workflow that is gone" => [GOOD.merge("uses" => "./.github/workflows/reusable-gone.yml"), "is not there"],
  "a workflow that cannot be called" => [GOOD.merge("uses" => "./.github/workflows/reusable-closed.yml"), "cannot be called"],
  "an input that was taken away" => [GOOD.merge("with" => { "target" => "a", "publish" => true }), "takes no input publish"],
  "a missing input" => [GOOD.merge("with" => {}), "needs the input target"],
  "an input of another type" => [GOOD.merge("with" => { "target" => "a", "push" => "yes" }), "as a boolean"],
  "a missing secret" => [GOOD.reject { |key, _| key == "secrets" }, "needs the secret TOKEN"],
  "every secret at once" => [GOOD.merge("secrets" => "inherit"), "never inherited"],
  "a permission that a skipped job asks for" => [GOOD.merge("permissions" => { "contents" => "read" }), "job publish asks for packages: write"],
  "no grant at all" => [GOOD.reject { |key, _| key == "permissions" }, "grants no permission"]
}.each do |what, (job, message)|
  problems = fits.call(job)
  raise "#{what} was not seen: #{problems}" unless problems.any? { |problem| problem.include?(message) }
end
problems = fits.call(GOOD, { "y" => { "needs" => "x", "if" => "needs.x.outputs.ran == 'true'" } })
raise "an output that does not exist was not seen" unless problems.any? { |problem| problem.include?("has no output ran") }

puts "templates: ok"
