# The checks in one job (reusable-checks.yml) are the lint and docs tiers and nothing else: the file is what
# .github/scripts/one-job.rb writes, no check of a tier is missing, and one that fails keeps no other from running.
require "open3"
require "yaml"

ROOT = File.expand_path("../..", __dir__)
def load(path) = YAML.safe_load_file(File.join(ROOT, path))
def fail!(message) = raise(message)

written, status = Open3.capture2("ruby", File.join(ROOT, ".github/scripts/one-job.rb"), "--print")
fail!("the generator fails") unless status.success?
fail!("a check was changed in its tier alone: run .github/scripts/one-job.rb") unless written == File.read(File.join(ROOT, ".github/workflows/reusable-checks.yml"))

checks = load(".github/workflows/reusable-checks.yml")
jobs = checks.fetch("jobs")
fail!("one job is what it is for: #{jobs.keys}") unless jobs.size == 1
job = jobs.values.first
fail!("it may only read") unless job["permissions"] == { "contents" => "read" } && checks["permissions"] == {}
steps = job.fetch("steps")
fail!("the whole history is what the search for secrets reads") unless steps.first.dig("with", "fetch-depth") == 0

# Every script of the tiers is here, word for word. Only the name of the grace period differs.
tiers = %w[lint docs latest-release openssf].to_h { |name| [name, load(".github/workflows/reusable-#{name}.yml")] }
theirs = tiers.values.flat_map { |tier| tier["jobs"].values.flat_map { |body| Array(body["steps"]) } }.reject { |step| step["uses"].to_s.start_with?("actions/checkout@") }
theirs.each do |step|
  mine = steps.find { |item| item["name"] == step["name"] } || fail!("not in the one job: #{step["name"]}")
  env = (step["env"] || {}).transform_values { |value| value.to_s.gsub("inputs.grace-days", "inputs.latest-release-grace-days") }
  same = mine["run"] == step["run"] && mine["uses"] == step["uses"] && (mine["env"] || {}).transform_values(&:to_s) == env
  fail!("#{step["name"]}: another step than that of its tier") unless same
end
fail!("a step that no tier has") unless steps.size - 1 == theirs.map { |step| step["name"] }.uniq.size
steps.drop(1).each { |step| fail!("#{step["name"]}: runs after a check that failed, too") unless step["if"].to_s.start_with?("${{ !cancelled()") }

# What the tiers take, it takes, with the same defaults; and what their jobs are switched off by, switches off its steps.
taken = ->(workflow) { (workflow["on"] || workflow[true]).dig("workflow_call", "inputs") }
fail!("the inputs are those of the two tiers") unless taken.call(checks) == taken.call(tiers["lint"]).merge(taken.call(tiers["docs"]))
tiers.values_at("lint", "docs").each do |tier|
  tier["jobs"].each_value do |body|
    Array(body["steps"]).each do |step|
      next if body["if"].nil? || step["uses"].to_s.start_with?("actions/checkout@") || ["Cache hook environments", "Install prek"].include?(step["name"])
      fail!("#{step["name"]}: #{body["if"]} has to switch it off") unless steps.find { |item| item["name"] == step["name"] }["if"].include?(body["if"])
    end
  end
end

# The caller to copy: the gate waits for the checks, all_green for everything, and no schedule spends minutes.
caller = load("templates/private-ci.yml")
fail!("private-ci.yml: a schedule runs without anybody asking") if (caller["on"] || caller[true]).key?("schedule")
others = caller["jobs"].keys - ["all_green"]
fail!("private-ci.yml: checks come first") unless caller.dig("jobs", "checks", "needs").nil? && (others - ["checks"]).all? { |id| caller.dig("jobs", id, "needs") == ["checks"] }
green = caller.dig("jobs", "all_green")
fail!("private-ci.yml: all_green waits for every job, always") unless green["needs"] == others && green["if"] == "${{ always() }}" && green["name"] == "all_green"
script = green["steps"].first["run"]
{ "success success" => true, "success skipped" => false, "failure success" => false, "success cancelled" => false }.each do |results, good|
  _, outcome = Open3.capture2e({ "RESULTS" => results }, "bash", "-e", "-c", script)
  fail!("private-ci.yml: #{results}: #{outcome.success?}") unless outcome.success? == good
end
puts "one job: ok"
