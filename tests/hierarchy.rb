# Structure of every BalrogsGate workflow and caller template: tiers fire in order,
# all_green gates everything, and every external `uses:` is pinned.
require "json"
require "open3"
require "yaml"

ROOT = File.expand_path("..", __dir__)
TIER_ONE = %w[changes lint docs].freeze

def load(path) = YAML.safe_load_file(File.join(ROOT, path))
def needs(job) = Array(job["needs"])
def fail!(message) = raise(message)
def waits_for?(jobs, job, tier) = needs(job).include?(tier) || needs(job).any? { |n| needs(jobs[n] || {}).include?(tier) }

# Callers: changes, lint and docs first, technology gate after lint and docs, all_green last.
callers = Dir[File.join(ROOT, "templates/ci-*.yml")].map { |p| p.delete_prefix("#{ROOT}/") }
fail!("no CI templates") if callers.empty?
(callers + [".github/workflows/ci.yml"]).each do |path|
  jobs = load(path).fetch("jobs")
  gate = jobs.fetch("all_green") { fail!("#{path}: no all_green job") }
  fail!("#{path}: all_green must be named all_green") unless gate["name"] == "all_green"
  fail!("#{path}: all_green must run always()") unless gate["if"].to_s.include?("always()")
  others = jobs.keys - ["all_green"]
  fail!("#{path}: all_green must need #{others}") unless needs(gate).sort == others.sort
  fail!("#{path}: changes must not wait for another job") unless needs(jobs.fetch("changes")).empty?
  # Documentation is linted on every event, so the docs tier is never planned away.
  docs = jobs.fetch("docs") { fail!("#{path}: no docs job") }
  fail!("#{path}: docs must not wait for another job") unless needs(docs).empty? && docs["if"].nil?
  fail!("#{path}: docs must call reusable-docs.yml") unless docs["uses"].to_s.match?(%r{(\A\./|/)\.github/workflows/reusable-docs\.yml(@|\z)})
  later = others - TIER_ONE
  fail!("#{path}: no gate after lint") if later.empty?
  later.each do |name|
    job = jobs.fetch(name)
    %w[lint docs].each { |tier| fail!("#{path}: #{name} must wait for #{tier}") unless waits_for?(jobs, job, tier) }
    fail!("#{path}: #{name} must be planned by changes") unless job["if"].to_s.include?("needs.changes.outputs.run == 'true'")
  end
end

# Reusable workflows: within each, every job after the first waits for an earlier one.
ORDER = {
  "reusable-go.yml" => { "lint" => "modules", "test" => %w[modules lint], "vuln" => %w[modules lint] },
  "reusable-ansible.yml" => { "sanity" => "collection", "unit" => %w[collection sanity], "molecule" => "unit", "integration" => %w[collection unit] },
  "reusable-container.yml" => { "scan" => "hadolint", "publish" => "scan" },
  "reusable-release.yml" => { "test" => "lint", "build" => "test", "deploy-staging" => "build", "deploy-production" => "deploy-staging" }
}.freeze
ORDER.each do |file, edges|
  jobs = load(".github/workflows/#{file}").fetch("jobs")
  edges.each do |job, parent|
    fail!("#{file}: #{job} must need #{parent}") unless needs(jobs.fetch(job)) == Array(parent)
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

# The all_green script: skipped is green, failure or cancellation is red.
script = load("templates/ci-go.yml").dig("jobs", "all_green", "steps", 0, "run")
{ %w[success success skipped] => true, %w[success failure skipped] => false,
  %w[success success cancelled] => false }.each do |results, green|
  needs = %w[changes lint go].zip(results).to_h { |job, result| [job, { "result" => result }] }
  _, _, status = Open3.capture3({ "RESULTS" => JSON.generate(needs) }, "bash", "-e", "-c", script)
  fail!("all_green #{results} should be #{green ? 'green' : 'red'}") unless status.success? == green
end
# Publishing never happens from pull requests or merge-queue candidates.
publish = load(".github/workflows/reusable-container.yml").dig("jobs", "publish", "if")
%w[pull_request merge_group].each do |event|
  fail!("reusable-container.yml: publish must exclude #{event}") unless publish.include?("github.event_name != '#{event}'")
end
upload = release.dig("build", "steps").find { |step| step["uses"].to_s.start_with?("actions/upload-artifact@") }
fail!("reusable-release.yml: upload must include hidden files") unless upload.dig("with", "include-hidden-files") == true
puts "hierarchy: ok"
