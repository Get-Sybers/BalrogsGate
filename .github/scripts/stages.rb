#!/usr/bin/env ruby
# Writes .github/workflows/reusable-screen.yml: the first two stages of the staged gate, in one job. Each check is
# taken over word for word from the workflow that holds it, so it is changed there alone, and only the stage it
# belongs to stands here. Run it after such a change; tests/stages.rb holds the file to what this writes.
require_relative "tiers"

HOOKS = "Every hook over every file"

# Workflow, job, and the condition that switches its steps off. `only` names the steps that are taken, and
# without it every step of the job is.
Part = Struct.new(:workflow, :job, :condition, :only)
def part(workflow, job, condition = nil, only: nil) = Part.new(workflow, job, condition, only)

# What refuses a change by itself: the policy of the repository, secrets and workflows.
SCREEN = [
  part("lint", "structure", "inputs.structure"),
  part("lint", "hooks", only: ["Ansible takes its collections and roles from GitHub", "The hooks that every repository runs are there"]),
  part("lint", "pr-title", "github.event_name == 'pull_request'"),
  part("latest-release", "latest-release", "inputs.latest-release"),
  part("openssf", "practices", "inputs.openssf"),
  part("lint", "secrets")
].freeze
# What needs no toolchain of a language beyond gofmt.
QUICK = [
  part("docs", "markdown", "inputs.markdown"),
  part("docs", "links", "inputs.links"),
  part("docs", "spelling", "inputs.spelling"),
  part("go", "lint", "inputs.go", only: ["gofmt"]),
  part("container", "hadolint", "steps.dockerfiles.outputs.dockerfiles != '[]'"),
  part("image-version", "version", "inputs.version-arg != ''"),
  part("lint", "comments", "inputs.comment-budget > 0")
].freeze
ONCE = ["Cache hook environments", "Install prek"].freeze
# This condition belongs to the workflow that the step comes from and says nothing here.
THEIRS = ["inputs.stage != 'lint'"].freeze
# The hooks of the screen. Every other one is a quick lint.
EARLY = %w[
  actionlint check-added-large-files check-case-conflict check-dependabot check-github-workflows
  check-illegal-windows-names check-merge-conflict check-symlinks destroyed-symlinks detect-private-key
  forbid-submodules pinact zizmor
].freeze

def on(terms) = "        if: ${{ #{['!cancelled()', *terms].compact.map { |term| term.match?(/[=>|]/) ? "(#{term})" : term }.join(' && ')} }}\n"

# One step under its new condition, with what is named differently here.
def placed(step, *terms)
  own = step[/^        if: (.*)\n/, 1]
  own = nil if THEIRS.include?(own)
  step.sub(/^        if: .*\n/, "").sub("\n") { "\n#{on([*terms, own])}" }
      .gsub("inputs.grace-days", "inputs.latest-release-grace-days")
      .gsub("needs.images.outputs.dockerfiles", "steps.dockerfiles.outputs.dockerfiles")
      .gsub("prek-${{ runner.os }}", "prek-${{ inputs.stage }}-${{ runner.os }}")
end

def taken(parts, *stage)
  parts.flat_map do |part|
    steps = Tiers.steps(part.workflow, part.job).reject { |step| Tiers.title(step).start_with?("Checkout") || ONCE.include?(Tiers.title(step)) }
    if part.only
      missing = part.only - steps.map { |step| Tiers.title(step) }
      raise "reusable-#{part.workflow}.yml no longer has the steps #{missing}" unless missing.empty?
      steps = steps.select { |step| part.only.include?(Tiers.title(step)) }
    end
    steps.map { |step| placed(step, *stage, part.condition) }
  end
end

hook_steps = Tiers.steps("lint", "hooks").to_h { |step| [Tiers.title(step), step] }
hooks = lambda do |name, list, stage|
  step = hook_steps.fetch(HOOKS).sub(HOOKS, name).sub("${{ inputs.skip-hooks }}", "${{ steps.hooks.outputs.#{list} }}")
  placed(step, stage)
end
setup_go = Tiers.source("go")[%r{uses: (actions/setup-go@.*)$}, 1]
checkout = Tiers.source("lint")[%r{uses: (actions/checkout@.*)$}, 1]

IN_SCREEN = "inputs.stage != 'quick'"
AFTER_SCREEN = "steps.screened.outcome == 'success'"

which_hooks = <<~STEP.gsub(/^(?=.)/, "      ").sub("\n") { "\n#{on([])}" }
  - name: Which hook runs in which stage
    id: hooks
    env:
      EARLY: >-
        #{EARLY.each_slice(4).map { |ids| ids.join(' ') }.join("\n      ")}
      LEFT_OUT: ${{ inputs.skip-hooks }}
      GO: ${{ inputs.go }}
      ANSIBLE: ${{ inputs.ansible }}
    run: |
      set -euo pipefail
      config=.pre-commit-config.yaml
      [[ -f .github/.pre-commit-config.yaml ]] && config=.github/.pre-commit-config.yaml
      hooks="$(yq -r '.repos[].hooks[].id' "$config" | sort -u)"
      # Each list names what its stage skips. The gitleaks hook reads staged files, and here none is:
      # the search through the history is the check.
      screen="gitleaks,$LEFT_OUT"
      quick="gitleaks,$LEFT_OUT"
      while IFS= read -r hook; do
        if [[ " $EARLY " == *" $hook "* ]]; then quick+=",$hook"; else screen+=",$hook"; fi
        # The third stage runs these over the language itself.
        case "$hook" in
          ansible-lint) [[ "$ANSIBLE" != true ]] || quick+=",$hook" ;;
          golangci-lint*) [[ "$GO" != true ]] || quick+=",$hook" ;;
          *) ;;
        esac
      done <<< "$hooks"
      {
        echo "screen=$screen"
        echo "quick=$quick"
      } >> "$GITHUB_OUTPUT"
STEP

# What a language manages itself with in a repository. Whoever switches it on has agreed to have it there, so what is
# missing is said here, in seconds, and not by a tool of the third stage.
prerequisites = <<~'STEP'.gsub(/^(?=.)/, "      ").sub("\n") { "\n#{on([IN_SCREEN, 'inputs.go || inputs.ansible'])}" }
  - name: Each language brings what it is managed with
    env:
      GO: ${{ inputs.go }}
      ANSIBLE: ${{ inputs.ansible }}
      COLLECTION: ${{ inputs.ansible-collection }}
      REQUIREMENTS: ${{ inputs.ansible-requirements }}
      PINS: ${{ inputs.ansible-pins }}
      CHANGELOG: ${{ inputs.ansible-changelog }}
      TOX: ${{ inputs.ansible-tox }}
    run: |
      set -euo pipefail
      status=0
      # File names come from the change under test: %q keeps each on its line.
      missing() {
        printf '::error title=%s::%s is on, and %q is missing. %s\n' "$1" "$1" "${2#./}" "$3"
        status=1
      }
      config=.pre-commit-config.yaml
      [[ -f .github/.pre-commit-config.yaml ]] && config=.github/.pre-commit-config.yaml
      pinned() {
        local rev
        rev="$(REPO="$2" yq -r '.repos[] | select(.repo == strenv(REPO)) | .rev' "$config" || true)"
        [[ -n "$rev" ]] || missing "$1" "$2" "The hooks' file names the version of the linter."
      }
      if [[ "$GO" == true ]]; then
        modules=0
        while IFS= read -r -d '' file; do
          if [[ "/$file" =~ /(testdata|vendor|third_party|node_modules)/ ]]; then continue; fi
          modules=$((modules + 1))
          folder="$(dirname -- "$file")"
          # A module that requires nothing has no go.sum, and Go writes none.
          if grep -qE '^require[[:space:](]' -- "$file" && [[ ! -f "$folder/go.sum" ]]; then
            missing Go "$folder/go.sum" "Commit what 'go mod tidy' writes."
          fi
          # golangci-lint looks in the module's folder and in each above it.
          at="$folder"
          until compgen -G "$at/.golangci.*" > /dev/null || compgen -G ".github/.golangci.*" > /dev/null; do
            if [[ "$at" == . ]]; then
              missing Go "$folder/.golangci.yml" "It may also stand at the root or under .github/."
              break
            fi
            at="$(dirname -- "$at")"
          done
        done < <(git ls-files -z -- ':(glob)**/go.mod')
        if (( modules == 0 )); then missing Go go.mod "'go mod init' writes it."; fi
        pinned Go https://github.com/golangci/golangci-lint
      fi
      if [[ "$ANSIBLE" == true ]]; then
        if [[ ! -f ansible.cfg && ! -f "$COLLECTION/ansible.cfg" ]]; then
          missing Ansible ansible.cfg "It stands at the root or in the collection's folder."
        fi
        needed=("$COLLECTION/galaxy.yml" "$COLLECTION/requirements.yml" "$REQUIREMENTS")
        if [[ "$TOX" == true ]]; then needed+=("$COLLECTION/tox-ansible.ini"); fi
        if [[ "$CHANGELOG" == true ]]; then needed+=("$COLLECTION/changelogs/config.yaml"); fi
        if [[ "$PINS" == true ]]; then needed+=("$COLLECTION/scripts/check_pins.py"); fi
        for file in "${needed[@]}"; do
          if [[ ! -f "$file" ]]; then missing Ansible "$file" "An input of the gate names another place, or switches the part off."; fi
        done
        pinned Ansible https://github.com/ansible/ansible-lint
      fi
      exit "$status"
STEP

screened = <<~STEP.gsub(/^(?=.)/, "      ")
  - name: The screen passed
    # Without a status function a step waits for the success of all before it. In the
    # stage `quick` those are the steps that prepare the hooks, and the screen was a job of its own.
    id: screened
    if: inputs.stage != 'screen'
    run: echo "Nothing was refused. The quick lint follows."
STEP

go_toolchain = <<~STEP.gsub(/^(?=.)/, "      ")
  - name: Set up Go for gofmt
  #{on([AFTER_SCREEN, "inputs.go"]).delete_prefix('      ').chomp}
    uses: #{setup_go}
    with:
      go-version: stable
      cache: false
STEP

dockerfiles = <<~'STEP'.gsub(/^(?=.)/, "      ").sub("\n") { "\n#{on([AFTER_SCREEN])}" }
  - name: Find the Dockerfiles
    id: dockerfiles
    run: |
      found="$(git ls-files -z | jq -Rsc '
        split("\u0000") | map(select(length > 0) | select(
          (split("/")[-1] | test("^(Dockerfile|Containerfile)(\\.|$)|\\.(Dockerfile|Containerfile)$"))
          and (test("\\.(j2|dockerignore)$|(^|/)(testdata|vendor|third_party|node_modules)/") | not)))')"
      echo "dockerfiles=$found" >> "$GITHUB_OUTPUT"
STEP

quick = taken(QUICK, AFTER_SCREEN)
# Each find stands before the first step that needs what it finds.
before = ->(title, step) { quick.insert(quick.index { |item| Tiers.title(item).start_with?(title) }, step) }
before.call("gofmt", go_toolchain)
before.call("Install hadolint", dockerfiles)

steps = [
  prerequisites,
  *taken(SCREEN, IN_SCREEN),
  which_hooks,
  *ONCE.map { |title| placed(hook_steps.fetch(title)) },
  hooks.call("The hooks of the screen over every file", "screen", IN_SCREEN),
  screened,
  hooks.call("Every other hook over every file", "quick", AFTER_SCREEN),
  *quick
]
names = steps.map { |step| Tiers.title(step) }
raise "two steps have the same name: #{names.tally.select { |_, count| count > 1 }.keys}" if names.uniq.size != names.size

body = steps.join
pins = Tiers.pins(%w[lint docs container]).select { |pin| body.include?("$#{pin[/\w+/]}") || body.include?("${#{pin[/\w+/]}}") }
inputs = %w[lint docs].map { |name| Tiers.inputs(name) }.join("\n")

# The languages, and the inputs of the Ansible gate that say where its files are. Those are taken over as they stand.
theirs = Tiers.inputs("ansible").split(/^(?=      [a-z])/).to_h { |text| [text[/\w[\w-]*/], text] }
LANGUAGES = <<~INPUTS + %w[collection requirements pins changelog tox].map { |name| theirs.fetch(name).sub(name, "ansible-#{name}").gsub(/^ {6}/, "").sub(/\n*\z/, "\n") }.join
  go:
    description: "Check Go: the repository has a go.mod, a go.sum where a module requires another, and a .golangci.yml"
    type: boolean
    default: false
  ansible:
    description: "Check Ansible: the repository has an ansible.cfg, and a collection with its galaxy.yml and requirements.yml"
    type: boolean
    default: false
INPUTS

Tiers.write("screen", <<~HEAD + inputs + "\n" + <<~MIDDLE + pins.join("\n") + "\n" + <<~TAIL + body)
  ---
  # Written by .github/scripts/stages.rb; do not edit. The checks are those of reusable-lint.yml, reusable-docs.yml
  # and the gates, in the order of the staged gate, reusable-gate.yml, which calls this.
  #
  # Stage 1, the screen, is what refuses a change by itself: a language without its own files, the policy of the
  # repository, secrets and workflows. Stage 2, the quick lint, needs no toolchain of a language. All checks of a
  # stage run and report, and the second stage starts only when the first has passed.
  #
  # The checks take seconds, and most of a job is its setup, so a stage is one job. A private repository, where
  # GitHub bills each job as a full minute at least, runs both stages in one: `stage: both`.
  name: Reusable | Screen and quick lint

  on:
    workflow_call:
      inputs:
        stage:
          description: "`screen` for the first stage, `quick` for the second, `both` for one after the other in this job"
          type: string
          default: both
        #{LANGUAGES.gsub(/^(?=.)/, '      ').strip}
        version-arg:
          description: >-
            Build argument that holds an image's version in its Dockerfile, as in `ARG NAME=v1.2.3`. Set, a pull
            request that changes such a Dockerfile has to raise it.
          type: string
          default: ""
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
        - name: Checkout
          uses: #{checkout}
          with:
            persist-credentials: false
            # The search for secrets reads the whole history, and the quick lint a change and its base.
            fetch-depth: ${{ inputs.stage == 'quick' && '2' || '0' }}
TAIL
