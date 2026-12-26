# Structure of every BalrogsGate workflow and caller template: tiers fire in order,
# the verdict judges every job, all_green passes it on, and every external `uses:` is pinned.
require "yaml"

ROOT = File.expand_path("..", __dir__)
TIER_ONE = %w[changes lint docs].freeze
TAIL = %w[verdict all_green].freeze
# Stands beside the gate and blocks nothing: it names what no CI job runs.
BESIDE = %w[tested].freeze
# Comes after the gate and is no part of it: it publishes what the gate has passed.
AFTER = %w[release].freeze

def load(path) = YAML.safe_load_file(File.join(ROOT, path))
def needs(job) = Array(job["needs"])
def fail!(message) = raise(message)
def waits_for?(jobs, job, tier) = needs(job).include?(tier) || needs(job).any? { |n| needs(jobs[n] || {}).include?(tier) }

# Callers: changes, lint and docs first, technology gate after lint and docs, then the verdict and all_green.
callers = Dir[File.join(ROOT, "templates/ci-*.yml")].map { |p| p.delete_prefix("#{ROOT}/") }
fail!("no CI templates") if callers.empty?
(callers + [".github/workflows/ci.yml"]).each do |path|
  jobs = load(path).fetch("jobs")
  others = jobs.keys - TAIL - BESIDE - AFTER
  planned = others.select { |name| jobs[name]["if"].to_s.include?("needs.changes.outputs.run") }
  # all_green is the required check. It judges nothing itself: it passes on the verdict.
  gate = jobs.fetch("all_green") { fail!("#{path}: no all_green job") }
  fail!("#{path}: all_green must be named all_green") unless gate["name"] == "all_green"
  fail!("#{path}: all_green must run always()") unless gate["if"].to_s.include?("always()")
  fail!("#{path}: all_green must wait for the verdict alone") unless needs(gate) == ["verdict"]
  fail!("#{path}: all_green must hold no permission") unless gate["permissions"] == { "contents" => "none" }
  steps = gate.fetch("steps")
  fail!("#{path}: all_green must pass on the verdict and do nothing else") unless
    steps.size == 1 && steps[0]["env"] == { "VERDICT" => "${{ needs.verdict.result }}" } && steps[0]["run"] == 'test "$VERDICT" = success'
  # The verdict waits for every other job and is BalrogsGate's own judgement of them.
  verdict = jobs.fetch("verdict") { fail!("#{path}: no verdict job") }
  fail!("#{path}: verdict must run always()") unless verdict["if"].to_s.include?("always()")
  fail!("#{path}: verdict must wait for #{others}") unless needs(verdict).sort == others.sort
  fail!("#{path}: verdict must call reusable-all-green.yml") unless
    verdict["uses"].to_s.match?(%r{(\A\./|/)\.github/workflows/reusable-all-green\.yml(@|\z)})
  fail!("#{path}: verdict must hold no permission") unless verdict["permissions"] == { "contents" => "none" }
  fail!("#{path}: verdict must be handed every result") unless verdict.dig("with", "results") == "${{ toJSON(needs) }}"
  # Only a plan that said `false` lets a job off; one that said nothing asks for everything.
  excuse = "${{ needs.changes.outputs.run == 'false' && '#{planned.join(' ')}' || '' }}"
  fail!("#{path}: verdict must let #{planned} off only when the plan said false") unless verdict.dig("with", "not-needed") == excuse
  # tested says what the checks do not prove. It must never hold up a merge, so nothing waits for it.
  # BalrogsGate runs it on itself. A caller template gets the job once a job here can run a template:
  # until then the check would name the template as a file that no CI job runs.
  fail!("#{path}: no tested job") if path == ".github/workflows/ci.yml" && !jobs.key?("tested")
  if (tested = jobs["tested"])
    fail!("#{path}: tested must wait for the plan alone and run whenever the plan did") unless needs(tested) == ["changes"] && tested["if"].nil?
    fail!("#{path}: tested must call reusable-tested.yml") unless
      tested["uses"].to_s.match?(%r{(\A\./|/)\.github/workflows/reusable-tested\.yml(@|\z)})
    fail!("#{path}: tested must be handed the plan's list") unless tested.dig("with", "untested") == "${{ needs.changes.outputs.untested }}"
    fail!("#{path}: tested must hold no permission") unless tested["permissions"] == { "contents" => "none" }
  end
  fail!("#{path}: nothing may wait for tested: it does not block") if jobs.any? { |_, job| needs(job).include?("tested") }
  # A release waits for the whole gate, and the plan may leave it out. It starts on no pull request and no merge queue.
  if (release = jobs["release"])
    fail!("#{path}: release must wait for all_green") unless needs(release).include?("all_green") && (needs(release) - %w[all_green changes]).empty?
    condition = release["if"].to_s
    fail!("#{path}: release must name the events it starts on, and no pull request or merge queue") unless
      condition.include?("github.event_name == 'push'") && !condition.match?(/pull_request|merge_group|!=\s*'(?!false')/)
  end
  fail!("#{path}: changes must not wait for another job") unless needs(jobs.fetch("changes")).empty? && jobs["changes"]["if"].nil?
  # Documentation is linted on every event, so the docs tier is never planned away.
  docs = jobs.fetch("docs") { fail!("#{path}: no docs job") }
  fail!("#{path}: docs must not wait for another job") unless needs(docs).empty? && docs["if"].nil?
  fail!("#{path}: docs must call reusable-docs.yml") unless docs["uses"].to_s.match?(%r{(\A\./|/)\.github/workflows/reusable-docs\.yml(@|\z)})
  # A caller's lint tier runs on every event too; BalrogsGate plans its own lint job.
  fail!("#{path}: lint must not be planned away") if path.start_with?("templates/") && planned.include?("lint")
  later = others - TIER_ONE
  fail!("#{path}: no gate after lint") if later.empty?
  later.each do |name|
    job = jobs.fetch(name)
    %w[lint docs].each { |tier| fail!("#{path}: #{name} must wait for #{tier}") unless waits_for?(jobs, job, tier) }
  end
  planned.each do |name|
    fail!("#{path}: #{name} must wait for changes") unless needs(jobs[name]).include?("changes")
    fail!("#{path}: #{name} must run unless the plan said false") unless jobs[name]["if"] == "needs.changes.outputs.run != 'false'"
  end
  fail!("#{path}: every gate after lint must be planned by changes") unless (later - planned).empty?
end

# Reusable workflows: within each, every job after the first waits for an earlier one.
ORDER = {
  "reusable-go.yml" => { "lint" => "modules", "test" => %w[modules lint], "fuzz" => %w[modules lint], "fuzz-issues" => "fuzz", "vuln" => %w[modules lint] },
  "reusable-ansible.yml" => { "sanity" => "collection", "unit" => %w[collection sanity], "molecule" => %w[collection unit], "integration" => %w[collection unit] },
  "reusable-container.yml" => { "hadolint" => "images", "scan" => %w[images hadolint] },
  "reusable-release-image.yml" => { "ask" => "ready", "candidate" => "ready", "publish" => %w[ready candidate], "answer" => %w[ready candidate publish] },
  "reusable-release.yml" => { "test" => "lint", "build" => "test", "deploy-staging" => "build", "deploy-production" => "deploy-staging" }
}.freeze
ORDER.each do |file, edges|
  jobs = load(".github/workflows/#{file}").fetch("jobs")
  edges.each do |job, parent|
    fail!("#{file}: #{job} must need #{parent}") unless needs(jobs.fetch(job)) == Array(parent)
  end
end
# GitHub does not merge the run defaults of a job into the file's: a job that has
# its own and names no shell runs `bash -e` without pipefail, and PowerShell on Windows.
Dir[File.join(ROOT, ".github/workflows/*.yml"), File.join(ROOT, "templates/*.yml")].each do |file|
  YAML.safe_load_file(file).fetch("jobs").each do |name, job|
    run = job.dig("defaults", "run") or next
    fail!("#{File.basename(file)}: #{name} has run defaults of its own and must name its shell") unless run["shell"] == "bash"
  end
end

# A skipped matrix job is listed under its name as written, so a job that can be skipped has no name expression.
Dir[File.join(ROOT, ".github/workflows/reusable-*.yml")].each do |file|
  YAML.safe_load_file(file).fetch("jobs").each do |id, job|
    next unless job.key?("if") || job.key?("needs")
    fail!("#{File.basename(file)}: #{id} can be skipped, so its name must hold no expression") if job["name"].to_s.include?("${{")
  end
end
release = load(".github/workflows/reusable-release.yml").fetch("jobs")
%w[deploy-staging deploy-production].zip(%w[staging production]).each do |job, env|
  fail!("reusable-release.yml: #{job} must use #{env}") unless release.dig(job, "environment", "name") == env
end
%w[lint test build].each do |job|
  fail!("reusable-release.yml: #{job} must not get OIDC") if release.dig(job, "permissions", "id-token")
end

# A download that is refused once is tried again: GitHub answers 403 or 503 now and then.
Dir[File.join(ROOT, ".github/workflows/*.yml")].each do |file|
  File.readlines(file).grep(/^\s*curl /).each do |line|
    fail!("#{File.basename(file)}: a download must be tried again: #{line.strip}") unless line.include?(" --retry 5 --retry-all-errors --retry-delay 5 ")
  end
end

# Nothing that is published comes from a cache, whose files nobody signs. setup-go caches unless it is told not to.
Dir[File.join(ROOT, ".github/workflows/reusable-release*.yml")].each do |file|
  YAML.safe_load_file(file)["jobs"].each do |id, job|
    Array(job["steps"]).each do |step|
      cached = step["uses"].to_s.start_with?("actions/cache") || step.dig("with", "cache") ||
               (step["uses"].to_s.start_with?("actions/setup-go@") && step.dig("with", "cache") != false)
      fail!("#{File.basename(file)}: #{id}: #{step["name"]}: a release takes nothing from a cache") if cached
    end
  end
end

# Pinning: third-party actions by full SHA with a version comment; BalrogsGate by release tag placeholder.
files = Dir[File.join(ROOT, ".github/workflows/*.yml")] + Dir[File.join(ROOT, "templates/*.yml")]
files.each do |file|
  File.readlines(file).each_with_index do |line, index|
    next unless (ref = line[/^\s*(?:-\s*)?uses:\s*(\S+)/, 1])
    ok = ref.start_with?("./.github/workflows/") ||
         ref.match?(%r{\AGet-Sybers/BalrogsGate/\.github/workflows/reusable-[a-z0-9-]+\.yml@REPLACE_WITH_BALROGSGATE_VERSION\z}) ||
         (ref.match?(/@[0-9a-f]{40}\z/) && line.match?(/# v\d+\.\d+\.\d+\s*$/))
    fail!("#{file}:#{index + 1}: unpinned or unexpected uses: #{ref}") unless ok
  end
end

upload = release.dig("build", "steps").find { |step| step["uses"].to_s.start_with?("actions/upload-artifact@") }
fail!("reusable-release.yml: upload must include hidden files") unless upload.dig("with", "include-hidden-files") == true
puts "hierarchy: ok"
