# Structure of every BalrogsGate workflow and caller template: the stages follow each other, no check stands in two of them,
# the verdict judges every job, all_green passes it on, and every external `uses:` is pinned.
require "fileutils"
require "open3"
require "tmpdir"
require "yaml"

Encoding.default_external = Encoding::UTF_8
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
def waits_for?(jobs, job, tier) = needs(job).any? { |name| name == tier || waits_for?(jobs, jobs[name] || {}, tier) }

# Callers: changes, lint and docs first, technology gate after lint and docs, then the verdict and all_green.
callers = Dir[File.join(ROOT, "templates/ci-*.yml")].map { |p| p.delete_prefix("#{ROOT}/") }
fail!("no CI templates") if callers.empty?
callers.each do |path|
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
  # A caller's lint tier runs on every event too.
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

# BalrogsGate's own CI: screen, then lint, then the tests, and all_green over them. Each stage starts behind the one before it.
ci = load(".github/workflows/ci.yml")
own = ci.fetch("jobs")
TESTS = %w[molecule test go ansible collection image].freeze
fail!("ci.yml: its jobs are #{own.keys}") unless own.keys.sort == (%w[changes screen lint asked release-checks tested verdict all_green] + TESTS).sort
fail!("ci.yml: the screen waits for nothing, and lint for the screen; neither can be left out") unless
  needs(own["screen"]).empty? && needs(own["lint"]) == ["screen"] && %w[screen lint changes asked].none? { |name| own[name].key?("if") }
TESTS.each do |name|
  fail!("ci.yml: #{name} starts behind lint, unless the plan said that it is not needed") unless
    needs(own[name]) == %w[changes lint] && own[name]["if"] == "needs.changes.outputs.run != 'false'"
end
fail!("ci.yml: what only a release needs starts behind lint, and only when it is asked for") unless
  needs(own["release-checks"]) == %w[lint asked] && own["release-checks"]["if"] == "needs.asked.outputs.release-checks == 'true'"
fail!("ci.yml: the verdict waits for every job but `tested`") unless needs(own["verdict"]).sort == (own.keys - %w[tested verdict all_green]).sort
fail!("ci.yml: the verdict and all_green always run") unless %w[verdict all_green].all? { |name| own[name]["if"] == "${{ always() }}" }
fail!("ci.yml: only an answer that says `false` lets a job off") unless own.dig("verdict", "with", "not-needed").split("\n").map(&:strip).join(" ") ==
  "${{ needs.changes.outputs.run == 'false' && '#{TESTS.join(' ')}' || '' }} ${{ needs.asked.outputs.release-checks == 'false' && 'release-checks' || '' }}"
fail!("ci.yml: all_green passes on the verdict") unless needs(own["all_green"]) == ["verdict"] && own.dig("all_green", "steps", 0, "run") == 'test "$VERDICT" = success'
fail!("ci.yml: nothing waits for tested, which blocks nothing") unless needs(own["tested"]) == ["changes"]
# The release checks run when a release asks for them, and when a pull request changes one of the workflows in them.
decide = own.dig("asked", "steps").find { |step| step["id"] == "asked" }.fetch("run")
FLOWS = ".github/workflows".freeze
answer = lambda do |event, asked, *changed|
  Dir.mktmpdir("asked-") do |dir|
    FileUtils.mkdir_p(File.join(dir, FLOWS))
    FileUtils.cp(Dir[File.join(ROOT, FLOWS, "*.yml")], File.join(dir, FLOWS))
    git = ->(*args) { system("git", "-C", dir, "-c", "user.name=t", "-c", "user.email=t@example.invalid", "-c", "commit.gpgsign=false", *args, out: File::NULL, exception: true) }
    git.call("init", "-q")
    git.call("add", "-A")
    git.call("commit", "-qm", "base")
    changed.each { |file| File.write(File.join(dir, file), "# changed\n", mode: "a") }
    git.call("add", "-A")
    git.call("commit", "-qm", "change", "--allow-empty")
    out, status = Open3.capture2e({ "ASKED" => asked.to_s, "EVENT" => event, "GITHUB_OUTPUT" => File.join(dir, "output") }, "bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", decide, chdir: dir)
    fail!("ci.yml: asked: #{out}") unless status.success?
    File.read(File.join(dir, "output"))[/\Arelease-checks=(true|false)\n\z/, 1]
  end
end
{ ["workflow_dispatch", true] => "true", ["push", false, "#{FLOWS}/reusable-lint.yml"] => "false", ["pull_request", false] => "false", ["pull_request", false, "README.md"] => "false",
  ["pull_request", false, "#{FLOWS}/reusable-lint.yml"] => "true", ["pull_request", false, "README.md", "#{FLOWS}/release-checks.yml"] => "true",
  # One that such a workflow calls in its turn, and a gate, which has a job of its own.
  ["pull_request", false, "#{FLOWS}/reusable-openssf.yml"] => "true", ["pull_request", false, "#{FLOWS}/reusable-gate-test-go.yml"] => "false" }.each do |given, wanted|
  got = answer.call(*given)
  fail!("ci.yml: the release checks for #{given}: #{got.inspect}, and not #{wanted}") unless got == wanted
end
# A release calls the stages below it, and publishes only behind them.
publishing = load(".github/workflows/release.yml").fetch("jobs")
fail!("release.yml: it has to call ci.yml with the release checks") unless
  publishing.dig("gates", "uses") == "./.github/workflows/ci.yml" && publishing.dig("gates", "with") == { "release-checks" => true } && publishing.dig("gates", "if") == "${{ inputs.publish }}"
fail!("release.yml: read, gates, publish, cases, in this order") unless %w[gates publish cases].map { |name| needs(publishing[name]) } == [%w[read], %w[gates], %w[publish]]
fail!("release.yml: it starts by hand") if load(".github/workflows/release.yml")[true].keys.sort != %w[pull_request workflow_dispatch]
# No check stands in two stages: a test gate lints nothing.
LINTERS = /golangci-lint|gofmt|\bgo vet\b|go mod tidy|hadolint|ansible-lint|antsibull-changelog|check_pins|sanity|shellcheck|yamllint|markdownlint/i
gates = Dir[File.join(ROOT, ".github/workflows/reusable-gate-test-*.yml")]
fail!("there are #{gates.size} test gates") if gates.size < 3
gates.each do |file|
  File.readlines(file).each_with_index { |line, index| fail!("#{File.basename(file)}:#{index + 1}: a test gate lints: #{line.strip}") if !line.match?(/^\s*#/) && line.match?(LINTERS) }
end

# Reusable workflows: within each, every job after the first waits for an earlier one.
ORDER = {
  "reusable-gate-test-go.yml" => { "test" => "modules", "fetch" => "modules", "fuzz" => "modules", "fuzz-issues" => "fuzz", "vuln" => "modules" },
  "reusable-gate-test-ansible.yml" => { "unit" => "environments", "molecule" => %w[environments unit], "integration" => %w[environments unit] },
  "reusable-gate-test-container.yml" => { "scan" => "images" },
  "reusable-go.yml" => { "lint" => "modules", "test" => "lint" },
  "reusable-ansible.yml" => { "sanity" => "collection", "test" => %w[collection sanity] },
  "reusable-container.yml" => { "hadolint" => "images", "scan" => "hadolint" },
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
