# The templates of callers that have not moved to the stages. A title or a text that is edited starts nothing: the check of the
# title reads it as it is now, so whoever has put it right starts that check again.
require "yaml"

ROOT = File.expand_path("../..", __dir__)
callers = Dir[File.join(ROOT, "templates/{ci-*,private-ci}.yml")]
raise "only #{callers.size} templates were found" if callers.size < 6
callers.each do |path|
  workflow = YAML.safe_load_file(path)
  types = workflow.fetch("on", workflow[true]).dig("pull_request", "types")
  raise "#{path}: a pull request starts it for #{types}" unless types == %w[opened synchronize reopened]
end
title = YAML.safe_load_file(File.join(ROOT, ".github/workflows/reusable-lint.yml")).dig("jobs", "pr-title", "steps", 0)
raise "the check of the title reads the one of the event" unless title["run"].include?('gh api "repos/$GITHUB_REPOSITORY/pulls/$NUMBER"') && title.dig("env", "NUMBER") == "${{ github.event.pull_request.number }}"
puts "caller triggers: ok"
