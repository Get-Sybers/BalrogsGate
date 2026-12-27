#!/usr/bin/env ruby
# Writes .github/workflows/reusable-screen.yml: the first two stages of the staged gate, in one job. Each check is
# taken over word for word from the workflow that holds it, so it is changed there alone, and only the stage it
# belongs to stands here. Run it after such a change; tests/stages.rb holds the file to what this writes.
require_relative "tiers"

HOOKS = "Every hook over every file"
GO_IS_HERE = "steps.languages.outputs.go == 'true'"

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
LINT = [
  part("docs", "markdown", "inputs.markdown"),
  part("docs", "links", "inputs.links"),
  part("docs", "spelling", "inputs.spelling"),
  part("go", "lint", GO_IS_HERE, only: ["gofmt"]),
  part("container", "hadolint", "steps.dockerfiles.outputs.dockerfiles != '[]'"),
  part("image-version", "version", "inputs.version-arg != ''"),
  part("lint", "comments", "inputs.comment-budget > 0")
].freeze
ONCE = ["Cache hook environments", "Install prek"].freeze
# This condition belongs to the workflow that the step comes from and says nothing here.
THEIRS = ["inputs.stage != 'lint'"].freeze
# The hooks of the screen. Every other one belongs to the lint.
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

IN_SCREEN = "inputs.stage != 'lint'"
AFTER_SCREEN = "steps.screened.outcome == 'success'"

which_hooks = <<~STEP.gsub(/^(?=.)/, "      ").sub("\n") { "\n#{on([])}" }
  - name: Which hook runs in which stage
    id: hooks
    env:
      EARLY: >-
        #{EARLY.each_slice(4).map { |ids| ids.join(' ') }.join("\n      ")}
      LEFT_OUT: ${{ inputs.skip-hooks }}
      GO: ${{ steps.languages.outputs.go }}
      COLLECTIONS: ${{ steps.languages.outputs.collections }}
    run: |
      set -euo pipefail
      config=.pre-commit-config.yaml
      [[ -f .github/.pre-commit-config.yaml ]] && config=.github/.pre-commit-config.yaml
      hooks="$(yq -r '.repos[].hooks[].id' "$config" | sort -u)"
      # Each list names what its stage skips. The gitleaks hook reads staged files, and here none is:
      # the search through the history is the check.
      screen="gitleaks,$LEFT_OUT"
      lint="gitleaks,$LEFT_OUT"
      while IFS= read -r hook; do
        if [[ " $EARLY " == *" $hook "* ]]; then lint+=",$hook"; else screen+=",$hook"; fi
        # The third stage runs these over the language itself.
        case "$hook" in
          ansible-lint) [[ "$COLLECTIONS" == '[]' ]] || lint+=",$hook" ;;
          golangci-lint*) [[ "$GO" != true ]] || lint+=",$hook" ;;
          *) ;;
        esac
      done <<< "$hooks"
      {
        echo "screen=$screen"
        echo "lint=$lint"
      } >> "$GITHUB_OUTPUT"
STEP

# A repository says which languages it holds by the files that it manages them with. The search takes no time, so each
# stage does it for itself, and it is where a language that is only half there is refused.
languages = <<~'STEP'.gsub(/^(?=.)/, "      ").sub("\n") { "\n#{on([])}" }
  - name: Find the languages by their own files
    id: languages
    run: |
      set -euo pipefail
      status=0
      # File names come from the change under test: %q keeps each on its line.
      missing() {
        printf '::error title=%s::%s is here, and %q is missing. %s\n' "$1" "$1" "${2#./}" "$3"
        status=1
      }
      say() { printf '%s\n' "$1" | tee -a "${GITHUB_STEP_SUMMARY:-/dev/null}"; }
      # The folders that hold a file of one of these names. Test data and other people's code are not the repository's.
      # shellcheck disable=SC2034 # `into` stands for the array that the caller names
      folders() {
        local -n into="$1"
        local name file
        shift
        for name in "$@"; do
          while IFS= read -r -d '' file; do
            if [[ ! "/$file" =~ /(testdata|vendor|third_party|node_modules)/ ]]; then into["$(dirname -- "$file")"]=1; fi
          done < <(git ls-files -z -- ":(glob)**/$name")
        done
      }
      config=.pre-commit-config.yaml
      [[ -f .github/.pre-commit-config.yaml ]] && config=.github/.pre-commit-config.yaml
      pinned() {
        local rev
        rev="$(REPO="$2" yq -r '.repos[] | select(.repo == strenv(REPO)) | .rev' "$config" || true)"
        [[ -n "$rev" ]] || missing "$1" "$2" "The hooks' file names the version of the linter."
      }

      declare -A modules=() collections=() settings=()
      folders modules go.mod go.sum
      folders collections galaxy.yml
      folders settings ansible.cfg

      go=false
      if (( ${#modules[@]} )); then
        go=true
        pinned Go https://github.com/golangci/golangci-lint
      fi
      for folder in "${!modules[@]}"; do
        say "Go: $(printf '%q' "$folder")"
        if [[ ! -f "$folder/go.mod" ]]; then
          missing Go "$folder/go.mod" "'go mod init' writes it."
        # A module that requires nothing has no go.sum, and Go writes none.
        elif grep -qE '^require[[:space:](]' -- "$folder/go.mod" && [[ ! -f "$folder/go.sum" ]]; then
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
      done

      # What each collection has, by its folder. A part whose file is not there does not run, and that is said.
      ansible='{}'
      if (( ${#collections[@]} + ${#settings[@]} )); then
        pinned Ansible https://github.com/ansible/ansible-lint
        if (( ${#collections[@]} == 0 )); then missing Ansible galaxy.yml "The Ansible gate checks a collection."; fi
      fi
      for folder in "${!collections[@]}"; do
        if [[ ! -f ansible.cfg && ! -f "$folder/ansible.cfg" ]]; then
          missing Ansible "$folder/ansible.cfg" "It may also stand at the root."
        fi
        if [[ ! -f "$folder/requirements.yml" ]]; then
          missing Ansible "$folder/requirements.yml" "It lists the collections that this one needs."
        fi
        toolchain=""
        for file in "$folder/test-requirements.txt" "$folder/requirements.txt" test-requirements.txt requirements.txt; do
          if [[ -f "$file" ]]; then
            toolchain="${file#./}"
            break
          fi
        done
        [[ -n "$toolchain" ]] || missing Ansible "$folder/test-requirements.txt" "It pins the toolchain, and may also be called requirements.txt or stand at the root."
        # Two pins of ansible-core that differ cannot be installed: the repository's own counts.
        core=false
        if [[ -n "$toolchain" ]] && grep -qiE '^ansible-core[[:space:]]*==' -- "$toolchain"; then core=true; fi
        has=()
        lacks=()
        for part in tox:tox-ansible.ini changelog:changelogs/config.yaml pins:scripts/check_pins.py; do
          if [[ -f "$folder/${part#*:}" ]]; then has+=("${part%%:*}"); else lacks+=("${part#*:}"); fi
        done
        say "Ansible: $(printf '%q' "$folder"), with ansible-lint, build${has[*]:+, ${has[*]}}${lacks[*]:+; not there: ${lacks[*]}}"
        ansible="$(jq -c --arg folder "$folder" --arg requirements "$toolchain" --argjson core "$core" '
          . + {($folder): {requirements: $requirements, core: $core,
            tox: ($ARGS.positional | contains(["tox"])), changelog: ($ARGS.positional | contains(["changelog"])),
            pins: ($ARGS.positional | contains(["pins"]))}}' --args "${has[@]}" <<< "$ansible")"
      done
      if (( ${#modules[@]} + ${#collections[@]} + ${#settings[@]} == 0 )); then
        say "No language with a gate of its own is here. Every other check runs."
      fi
      {
        echo "go=$go"
        echo "collections=$(jq -c keys <<< "$ansible")"
        echo "ansible=$ansible"
      } >> "$GITHUB_OUTPUT"
      exit "$status"
STEP

screened = <<~STEP.gsub(/^(?=.)/, "      ")
  - name: The screen passed
    # Without a status function a step waits for the success of all before it. In the
    # stage `lint` those are the steps that prepare the hooks, and the screen was a job of its own.
    id: screened
    if: inputs.stage != 'screen'
    run: echo "Nothing was refused. The lint follows."
STEP

go_toolchain = <<~STEP.gsub(/^(?=.)/, "      ")
  - name: Set up Go for gofmt
  #{on([AFTER_SCREEN, GO_IS_HERE]).delete_prefix('      ').chomp}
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

lint = taken(LINT, AFTER_SCREEN)
# Each find stands before the first step that needs what it finds.
before = ->(title, step) { lint.insert(lint.index { |item| Tiers.title(item).start_with?(title) }, step) }
before.call("gofmt", go_toolchain)
before.call("Install hadolint", dockerfiles)

steps = [
  languages,
  *taken(SCREEN, IN_SCREEN),
  which_hooks,
  *ONCE.map { |title| placed(hook_steps.fetch(title)) },
  hooks.call("The hooks of the screen over every file", "screen", IN_SCREEN),
  screened,
  hooks.call("Every other hook over every file", "lint", AFTER_SCREEN),
  *lint
]
names = steps.map { |step| Tiers.title(step) }
raise "two steps have the same name: #{names.tally.select { |_, count| count > 1 }.keys}" if names.uniq.size != names.size

body = steps.join
pins = Tiers.pins(%w[lint docs container]).select { |pin| body.include?("$#{pin[/\w+/]}") || body.include?("${#{pin[/\w+/]}}") }
inputs = %w[lint docs].map { |name| Tiers.inputs(name) }.join("\n")

Tiers.write("screen", <<~HEAD + inputs + "\n" + <<~MIDDLE + pins.join("\n") + "\n" + <<~TAIL + body)
  ---
  # Written by .github/scripts/stages.rb; do not edit. The checks are those of reusable-lint.yml, reusable-docs.yml
  # and the gates, in the order of the staged gate, reusable-gate.yml, which calls this.
  #
  # Stage 1, the screen, is what refuses a change by itself: a language that is only half there, the policy of the
  # repository, secrets and workflows. Stage 2, the lint, needs no toolchain of a language. All checks of a
  # stage run and report, and the second stage starts only when the first has passed.
  #
  # The checks take seconds, and most of a job is its setup, so a stage is one job. A private repository, where
  # GitHub bills each job as a full minute at least, runs both stages in one: `stage: both`.
  name: Reusable | Screen and lint

  on:
    workflow_call:
      inputs:
        stage:
          description: "`screen` for the first stage, `lint` for the second, `both` for one after the other in this job"
          type: string
          default: both
        version-arg:
          description: >-
            Build argument that holds an image's version in its Dockerfile, as in `ARG NAME=v1.2.3`. Set, a pull
            request that changes such a Dockerfile has to raise it.
          type: string
          default: ""
HEAD
      outputs:
        go:
          description: Whether the repository holds a Go module, `true` or `false`
          value: ${{ jobs.checks.outputs.go }}
        collections:
          description: The folder of each Ansible collection, as a JSON list
          value: ${{ jobs.checks.outputs.collections }}
        ansible:
          description: What each of those collections has, as a JSON object by its folder
          value: ${{ jobs.checks.outputs.ansible }}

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
      outputs:
        go: ${{ steps.languages.outputs.go }}
        collections: ${{ steps.languages.outputs.collections }}
        ansible: ${{ steps.languages.outputs.ansible }}
      steps:
        - name: Checkout
          uses: #{checkout}
          with:
            persist-credentials: false
            # The search for secrets reads the whole history, and the lint a change and its base.
            fetch-depth: ${{ inputs.stage == 'lint' && '2' || '0' }}
TAIL
