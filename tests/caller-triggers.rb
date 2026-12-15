require "yaml"

ROOT = File.expand_path("..", __dir__)
Dir[File.join(ROOT, "templates/ci-*.yml")].each do |path|
  workflow = YAML.safe_load_file(path)
  events = workflow.fetch("on", workflow[true])
  types = events.dig("pull_request", "types")
  raise "#{path}: missing pull request activity types" unless types == %w[opened synchronize reopened edited]
end
puts "caller triggers: ok"
