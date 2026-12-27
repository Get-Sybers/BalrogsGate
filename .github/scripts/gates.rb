#!/usr/bin/env ruby
# Writes the gates that hold checks of the tiers: reusable-screen.yml, reusable-lint-common.yml and
# reusable-lint-container.yml. Each check is taken over word for word from the workflow that holds it, so it is
# changed there alone. Run this after such a change; tests/gates.rb holds the files to what this writes.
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

DOCKERFILES = placed(indented(<<~'STEP'))
  - name: Find the Dockerfiles
    id: dockerfiles
    run: |
      found="$(git ls-files -z | jq -Rsc '
        split("\u0000") | map(select(length > 0) | select(
          (split("/")[-1] | test("^(Dockerfile|Containerfile)(\\.|$)|\\.(Dockerfile|Containerfile)$"))
          and (test("\\.(j2|dockerignore)$|(^|/)(testdata|vendor|third_party|node_modules)/") | not)))')"
      echo "dockerfiles=$found" >> "$GITHUB_OUTPUT"
      jq -r 'if . == [] then "There is no Dockerfile here, and nothing to lint." else "Dockerfiles: " + (map(tojson) | join(", ")) end' \
        <<< "$found" | tee -a "${GITHUB_STEP_SUMMARY:-/dev/null}"
STEP

# What a gate can be told: every input of the tiers that one of its steps reads.
KNOWN = (%w[lint docs].map { |name| Tiers.inputs(name) } + [<<~INPUT.gsub(/^/, "      ")]).join("\n").split(/^(?=      [a-z])/).to_h { |text| [text[/[\w-]+/], "#{text.rstrip}\n"] }.freeze
  version-arg:
    description: >-
      Build argument that holds an image's version in its Dockerfile, as in `ARG NAME=v1.2.3`. Set, a pull
      request that changes such a Dockerfile has to raise it.
    type: string
    default: ""
INPUT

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
    name: Reusable | #{name}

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

gate("screen", "Screen", <<~ABOUT, "0 # the search for secrets reads the whole history", [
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

gate("lint-common", "Lint", <<~ABOUT, "1", [
  The lint that every repository has, whatever its languages: every hook that the screen has not run, Markdown,
  links, spelling and the comment budget. The checks are those of reusable-lint.yml and reusable-docs.yml, in one
  job, because most of so short a job is its setup. All of them report. The hooks ansible-lint and golangci-lint
  belong to the gates of their languages, which run them over what they find.
ABOUT
  *hooks("common", "Every other hook over every file", <<~'LEAVE'.gsub("\n", "\n      ").strip),
    case " $EARLY ansible-lint golangci-lint golangci-lint-full golangci-lint-fmt golangci-lint-config-verify " in
      *" $hook "*) skip+=",$hook" ;;
      *) ;;
    esac
  LEAVE
  *part("docs", "markdown", "inputs.markdown").reject { |step| ONCE.include?(Tiers.title(step)) },
  *part("docs", "links", "inputs.links"),
  *part("docs", "spelling", "inputs.spelling"),
  *part("lint", "comments", "inputs.comment-budget > 0")
])

gate("lint-container", "Container lint", <<~ABOUT, "2 # a change and its base", [
  The gate of container images before one is built. It finds every Dockerfile by its name and runs hadolint over
  it, and a changed image has to raise its version. Without a Dockerfile there is nothing to do, and it passes.
  The checks are those of reusable-container.yml and reusable-image-version.yml.
ABOUT
  DOCKERFILES,
  *part("container", "hadolint", "steps.dockerfiles.outputs.dockerfiles != '[]'"),
  *part("image-version", "version", "inputs.version-arg != ''")
])
