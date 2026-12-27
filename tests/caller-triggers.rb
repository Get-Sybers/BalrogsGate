require "yaml"

ROOT = File.expand_path("..", __dir__)
Dir[File.join(ROOT, "templates/ci{,-*}.yml")].each do |path|
  workflow = YAML.safe_load_file(path)
  events = workflow.fetch("on", workflow[true])
  types = events.dig("pull_request", "types")
  raise "#{path}: missing pull request activity types" unless types == %w[opened synchronize reopened edited]
end
# BalrogsGate judges its own default branch too: a release is cut from a commit a run has seen.
own = YAML.safe_load_file(File.join(ROOT, ".github/workflows/ci.yml"))
events = own.fetch("on", own[true])
raise "ci.yml: must run on every push to main" unless events.dig("push", "branches") == ["main"]
raise "ci.yml: must run on every pull request to main" unless events.dig("pull_request", "branches") == ["main"]
raise "ci.yml: a run on main must never be cancelled by the next" unless own.dig("concurrency", "cancel-in-progress") == "${{ github.event_name == 'pull_request' }}"
puts "caller triggers: ok"
