#!/usr/bin/env ruby
# Writes what the gates take from the tiers and the technology gates: reusable-gate-screen.yml, and for the lint
# roles of get_sybers.pre_commit the pinned releases and the checks that are programs of their own. Each is taken
# over word for word from the workflow that holds it, so it is changed there alone. Run this after such a change;
# tests/gates.rb holds the files to what this writes, and the tables of the roles to the flags of the workflows.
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

# ---- the lint gate: what its roles take over
ROLES = "ansible_collections/get_sybers/pre_commit/roles"
# A check is a command in the table of its role. These four are programs of their own, and no module does their work.
SCRIPTS = {
  "pre_commit_common/files/comment-budget.sh" => ["lint", "comments", "Hold every file and the repository to the budget"],
  "pre_commit_common/files/documents.sh" => ["docs", "current", "The documents keep up with the files"],
  "pre_commit_go/files/structure.sh" => ["go", "lint", "Structure of the module"],
  "pre_commit_container/files/image-version.sh" => ["image-version", "version", "Hold every Dockerfile to its version"]
}.freeze
SCRIPTS.each do |file, (name, job, title)|
  run = YAML.safe_load(Tiers.source(name)).dig("jobs", job, "steps").find { |step| step["name"] == title }&.fetch("run") or raise "reusable-#{name}.yml: #{job} has no step #{title}"
  Tiers.put("#{ROLES}/#{file}", <<~HEAD + run)
    # shellcheck shell=bash disable=SC2154
    # The role hands it the variables that it reads and does not set.
    # Written by .github/scripts/gates.rb from reusable-#{name}.yml; do not edit.
  HEAD
end

PINS = Tiers.pins(%w[lint docs container]).to_h { |pin| pin.strip.delete('"').split(": ", 2) }.freeze
hashes = HOOK_STEPS.fetch("Install prek")[/^ *prek==.*?(?=^ *EOF)/m].gsub(/^ {10}/, "").gsub("$PREK_VERSION", PINS.fetch("PREK_VERSION"))
Tiers.put("#{ROLES}/pre_commit_common/files/prek.txt", "# Written by .github/scripts/gates.rb from reusable-lint.yml; do not edit.\n#{hashes}")

# Where a release is stands in tool-pins.yml, its version and checksum in the tiers. The program is its name in the archive.
LISTED = YAML.safe_load_file(File.join(Tiers::ROOT, ".github/tool-pins.yml"))["pins"].to_h { |pin| [pin["version"], pin] }.freeze
tools = { "lychee" => "lychee-x86_64-unknown-linux-gnu/lychee", "typos" => "typos", "scc" => "scc", "hadolint" => "hadolint" }.map do |name, program|
  pin = LISTED.fetch("#{name.upcase}_VERSION")
  version = PINS.fetch(pin["version"])
  tag, asset = [pin.fetch("tag", "v{version}"), pin["asset"]].map { |text| text.gsub("{version}", version) }
  <<~TOOL.gsub(/^/, "  ")
    #{name}:
      name: #{name}
      url: https://github.com/#{pin['github']}/releases/download/#{tag}/#{asset}
      checksum: sha256:#{PINS.fetch(pin['checksum'])}
      packed: #{asset.end_with?('.tar.gz')}
      program: #{program}
  TOOL
end
Tiers.put("#{ROLES}/pre_commit_unit/vars/main.yml", <<~HEAD + tools.join)
  ---
  # Written by .github/scripts/gates.rb from the tiers and .github/tool-pins.yml; do not edit.
  # The checks of this unit that failed. tasks/check.yml adds to it.
  __pre_commit_unit_refused: []
  # The whole environment of the account that lints.
  pre_commit_unit_surroundings: >-
    {{ dict(pre_commit_unit_passed_on | zip(query('ansible.builtin.env', *pre_commit_unit_passed_on))) | dict2items
       | rejectattr('value', 'equalto', '') | items2dict | combine(pre_commit_unit_environment) }}
  # The releases that more than one repository is linted with, each held to its checksum.
  pre_commit_unit_tools:
HEAD
