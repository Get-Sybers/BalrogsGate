#!/usr/bin/env ruby
# Writes .github/workflows/reusable-checks.yml: the lint and docs tiers in one job, for repositories whose every
# job is billed as a full minute. Each step is taken over word for word from the workflow that holds it, so a
# check is changed there alone. Run it after such a change; tests/one-job.rb holds the file to what this writes.
require "yaml"

ROOT = File.expand_path("../..", __dir__)
def source(name) = File.read(File.join(ROOT, ".github/workflows/reusable-#{name}.yml"), encoding: "UTF-8")

# The steps of one job as they are written, each from its `- name` to the next.
def steps(name, job)
  body = source(name)[/^  #{job}:\n(.*?)(?=^  [a-z][a-z-]*:\n|\z)/m, 1] or raise "reusable-#{name}.yml has no job #{job}"
  body[/^    steps:\n(.*)\z/m, 1].split(/^(?=      - name: )/).reject(&:empty?).map { |step| "#{step.rstrip}\n" }
end

# Workflow, job, and the condition that its tier puts on the job. The order is that of the report.
PARTS = [
  ["lint", "structure", "inputs.structure"],
  ["lint", "hooks", nil],
  ["docs", "markdown", "inputs.markdown"],
  ["docs", "links", "inputs.links"],
  ["docs", "spelling", "inputs.spelling"],
  ["lint", "secrets", nil],
  ["lint", "comments", "inputs.comment-budget > 0"],
  ["latest-release", "latest-release", "inputs.latest-release"],
  ["openssf", "practices", "inputs.openssf"],
  ["lint", "pr-title", "github.event_name == 'pull_request'"],
].freeze
# The tiers prepare the hooks twice, in two jobs. One job prepares them once.
ONCE = ["Cache hook environments", "Install prek"].freeze

seen = []
all = PARTS.flat_map do |name, job, condition|
  steps(name, job).filter_map do |step|
    title = step[/\A      - name: (.*)$/, 1]
    next if title.start_with?("Checkout") || (ONCE.include?(title) && seen.include?(title))
    seen << title
    own = step[/^        if: (.*)\n/, 1]
    # A step that finds something fails the job and lets the others still report.
    terms = ["!cancelled()", condition, own].compact.map { |term| term.match?(/[=>]/) ? "(#{term})" : term }
    step = step.sub(/^        if: .*\n/, "").sub("\n", "\n        if: ${{ #{terms.join(' && ')} }}\n")
    step.gsub("inputs.grace-days", "inputs.latest-release-grace-days")
  end
end
raise "two steps have the same name: #{seen.tally.select { |_, count| count > 1 }.keys}" if seen.uniq.size != seen.size

inputs = %w[lint docs].map { |name| source(name)[/^    inputs:\n(.*?)(?=^\S)/m, 1].rstrip }.join("\n")
pins = %w[lint docs].flat_map { |name| source(name)[/^env:\n(.*?)(?=^\S)/m, 1].lines.grep(/^  [A-Z]/).map(&:rstrip) }.uniq
raise "the tiers pin a tool differently" if pins.map { |pin| pin[/\w+/] }.uniq.size != pins.size

text = <<~HEAD + inputs + "\n" + <<~MIDDLE + pins.join("\n") + "\n" + <<~TAIL + all.join
  ---
  # Written by .github/scripts/one-job.rb; do not edit. The steps are those of reusable-lint.yml, reusable-docs.yml,
  # reusable-latest-release.yml and reusable-openssf.yml, in one job.
  #
  # GitHub bills each job of a private repository as a full minute at least. The two tiers are ten short jobs, so
  # there they cost ten minutes for two of work. A public repository pays nothing and calls the tiers themselves,
  # which run side by side and show each result by its name.
  name: Reusable | Checks in one job

  on:
    workflow_call:
      inputs:
HEAD

  permissions: {}

  env:
MIDDLE

  defaults:
    run:
      shell: bash

  jobs:
    checks:
      name: Checks
      runs-on: ubuntu-24.04
      timeout-minutes: 30
      permissions:
        contents: read
      steps:
        - name: Checkout (full history, for the search for secrets)
          uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
          with:
            persist-credentials: false
            fetch-depth: 0
TAIL
raise "the checkout is another than that of the tiers" unless source("lint").include?(text[/uses: (actions\/checkout@.*)$/, 1])

target = File.join(ROOT, ".github/workflows/reusable-checks.yml")
if ARGV == ["--print"] then puts text else File.write(target, text) end
