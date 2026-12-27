#!/usr/bin/env ruby
# Writes what the gates take from the tiers and the technology gates: reusable-gate-screen.yml, and for
# reusable-gate-lint.yml the scripts and pins that the lint roles of get_sybers.ci_deployment run. Each check is
# taken over word for word from the workflow that holds it, so it is changed there alone. Run this after such a
# change; tests/gates.rb holds the files to what this writes.
require "yaml"
require_relative "tiers"

HOOKS = "Every hook over every file"
ONCE = ["Cache hook environments", "Install prek"].freeze
# The hooks of the screen. Every other one belongs to the common lint, but for those of a language.
EARLY = %w[
  actionlint check-added-large-files check-case-conflict check-dependabot check-github-workflows
  check-illegal-windows-names check-merge-conflict check-symlinks destroyed-symlinks detect-private-key
  forbid-submodules pinact zizmor
].freeze
HOOK_STEPS = Tiers.steps("lint", "hooks").to_h { |step| [Tiers.title(step), step] }.freeze

def indented(text) = text.gsub(/^(?=.)/, "      ")

# One step that runs whatever failed before it, so that every check of a gate reports.
def placed(step, *terms)
  terms << step[/^        if: (.*)\n/, 1]
  terms = ["!cancelled()", *terms].compact.map { |term| term.match?(/[=>|]/) ? "(#{term})" : term }
  step.sub(/^        if: .*\n/, "").sub("\n") { "\n        if: ${{ #{terms.join(' && ')} }}\n" }
      .gsub("inputs.grace-days", "inputs.latest-release-grace-days")
      .gsub("needs.images.outputs.dockerfiles", "steps.dockerfiles.outputs.dockerfiles")
end

# The steps of one job, under the condition that switches the job off; `only` names the ones that are taken.
def part(workflow, job, condition = nil, only: nil)
  steps = Tiers.steps(workflow, job).reject { |step| Tiers.title(step).start_with?("Checkout") }
  missing = Array(only) - steps.map { |step| Tiers.title(step) }
  raise "reusable-#{workflow}.yml no longer has the steps #{missing}" unless missing.empty?
  steps.select { |step| only.nil? || only.include?(Tiers.title(step)) }.map { |step| placed(step, condition) }
end

# The hooks of one gate. `leave` is what the loop does with a hook, and prek skips what it names.
def hooks(gate, title, leave)
  which = indented(<<~STEP)
    - name: Which hooks run here
      id: hooks
      env:
        EARLY: >-
          #{EARLY.each_slice(4).map { |ids| ids.join(' ') }.join("\n      ")}
        LEFT_OUT: ${{ inputs.skip-hooks }}
      run: |
        set -euo pipefail
        config=.pre-commit-config.yaml
        [[ -f .github/.pre-commit-config.yaml ]] && config=.github/.pre-commit-config.yaml
        hooks="$(yq -r '.repos[].hooks[].id' "$config" | sort -u)"
        # The gitleaks hook reads staged files, and here none is: the screen searches the whole history.
        skip="gitleaks,$LEFT_OUT"
        while IFS= read -r hook; do
          #{leave}
        done <<< "$hooks"
        echo "skip=$skip" >> "$GITHUB_OUTPUT"
  STEP
  # Each gate keeps its own: the first to save would leave the other with half of them.
  set_up = ONCE.map { |name| placed(HOOK_STEPS.fetch(name)).gsub("prek-${{ runner.os }}", "prek-#{gate}-${{ runner.os }}") }
  run = HOOK_STEPS.fetch(HOOKS).sub(HOOKS, title).sub("${{ inputs.skip-hooks }}", "${{ steps.hooks.outputs.skip }}")
  [placed(which), *set_up, placed(run)]
end

# What a gate can be told: every input of the tier that one of its steps reads.
KNOWN = Tiers.inputs("lint").split(/^(?=      [a-z])/).to_h { |text| [text[/[\w-]+/], "#{text.rstrip}\n"] }.freeze

def gate(file, name, about, depth, steps)
  body = steps.join
  names = steps.map { |step| Tiers.title(step) }
  raise "#{file}: two steps have the same name: #{names.tally.select { |_, count| count > 1 }.keys}" if names.uniq.size != names.size
  pins = Tiers.pins(%w[lint docs container]).select { |pin| body.match?(/\$\{?#{pin[/\w+/]}\b/) }
  inputs = KNOWN.select { |input, _| body.match?(/inputs\.#{input}(?![\w-])/) }.values.join
  checkout = Tiers.source("lint")[%r{uses: (actions/checkout@.*)$}, 1]
  Tiers.write(file, <<~HEAD + inputs + <<~MIDDLE + pins.join("\n") + <<~TAIL + body)
    ---
    # Written by .github/scripts/gates.rb; do not edit.
    #{about.strip.gsub(/^/, '# ')}
    name: Reusable | Gate | #{name}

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
      gate:
        name: #{name}
        runs-on: ubuntu-24.04
        timeout-minutes: 20
        permissions:
          contents: read
        steps:
          - name: Checkout
            uses: #{checkout}
            with:
              persist-credentials: false
              fetch-depth: #{depth}
  TAIL
end

gate("gate-screen", "Screen", <<~ABOUT, "0 # the search for secrets reads the whole history", [
  The first gate: what refuses a change by itself. The policy of the repository, secrets in the whole history,
  and the hooks for workflows, private keys, merge conflicts, large files, symlinks and file names. The checks
  are those of reusable-lint.yml, in one job, because most of so short a job is its setup. All of them report.
ABOUT
  *part("lint", "structure", "inputs.structure"),
  *part("lint", "hooks", only: ["Ansible takes its collections and roles from GitHub", "The hooks that every repository runs are there"]),
  *part("lint", "pr-title", "github.event_name == 'pull_request'"),
  *part("latest-release", "latest-release", "inputs.latest-release"),
  *part("openssf", "practices", "inputs.openssf"),
  *part("lint", "secrets"),
  *hooks("screen", "The hooks of the screen over every file", %([[ " $EARLY " == *" $hook "* ]] || skip+=",$hook"))
])

# ---- the lint gate: one script to a check, for the role of its language
ROLES = ".github/ci-deployment/ansible_collections/get_sybers/ci_deployment/roles"
SCRIPTS = {
  "lint_common" => {
    "install-prek" => ["lint", "hooks", "Install prek"], "hooks" => ["lint", "hooks", HOOKS],
    "install-lychee" => ["docs", "links", "Install lychee (checksum pinned)"], "links" => ["docs", "links", "Relative links and anchors"],
    "install-typos" => ["docs", "spelling", "Install typos (checksum pinned)"], "spelling" => ["docs", "spelling", "Spelling in documentation"],
    "install-scc" => ["lint", "comments", "Install scc (checksum pinned)"],
    "comments" => ["lint", "comments", "Count comment and code lines", "Hold every file and the repository to the budget"]
  },
  "lint_go" => {
    "install-golangci-lint" => ["go", "lint", "Install golangci-lint from its release"], "structure" => ["go", "lint", "Structure of the module"],
    "gofmt" => ["go", "lint", "gofmt"], "vet" => ["go", "lint", "go vet"], "tidy" => ["go", "lint", "go mod tidy"],
    "golangci-lint" => ["go", "lint", "golangci-lint (.golangci.yml, config verified)"]
  },
  "lint_ansible" => {
    "install-toolchain" => ["ansible", "collection", "Install toolchain"], "install-collections" => ["ansible", "collection", "Install pinned collections"],
    "ansible-lint" => ["ansible", "collection", "ansible-lint (production profile)"], "pins" => ["ansible", "collection", "Pin discipline"],
    "changelog" => ["ansible", "collection", "Changelog fragments"], "build" => ["ansible", "collection", "Build artifact"],
    "sanity-environments" => ["ansible", "collection", "Generate supported sanity environments"],
    "sanity-collections" => ["ansible", "sanity", "Install pinned collections"],
    "sanity" => ["ansible", "sanity", "Give them to the environment", "Run tox-ansible sanity environment"]
  },
  "lint_container" => {
    "install-hadolint" => ["container", "hadolint", "Install hadolint (checksum pinned)"], "hadolint" => ["container", "hadolint", "Lint the Dockerfile of every image"],
    "image-version" => ["image-version", "version", "Hold every Dockerfile to its version"]
  }
}.freeze

SCRIPTS.each do |role, scripts|
  scripts.each do |file, (name, job, *titles)|
    steps = YAML.safe_load(Tiers.source(name)).dig("jobs", job, "steps")
    runs = titles.map { |title| steps.find { |step| step["name"] == title }&.fetch("run") || raise("reusable-#{name}.yml: #{job} has no step #{title}") }
    Tiers.put("#{ROLES}/#{role}/files/#{file}.sh", <<~HEAD + runs.map { |run| "#{run.rstrip}\n" }.join)
      # shellcheck shell=bash
      # Written by .github/scripts/gates.rb from reusable-#{name}.yml; do not edit.
    HEAD
  end
end

pins = Tiers.pins(%w[lint docs container]).map { |pin| "  #{pin.strip}\n" }
Tiers.put("#{ROLES}/lint_unit/vars/main.yml", <<~HEAD + pins.join + <<~TAIL + EARLY.map { |hook| "  - #{hook}\n" }.join)
  ---
  # Written by .github/scripts/gates.rb from the tiers; do not edit.
  # The version and checksum of each tool, as the scripts that install them read it.
  lint_unit_pins:
HEAD
  # The hooks that the gate before this one has run.
  lint_unit_screened:
TAIL
