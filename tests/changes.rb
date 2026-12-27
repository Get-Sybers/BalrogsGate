# Behaviour of the reusable change planner (.github/workflows/reusable-changes.yml):
# what runs the gate, what does not, and that a file no rule places fails the plan.
require "fileutils"
require "json"
require "open3"
require "tmpdir"
require "yaml"

ROOT = File.expand_path("..", __dir__)
JOB = YAML.safe_load_file(File.join(ROOT, ".github/workflows/reusable-changes.yml")).dig("jobs", "plan")
PLAN = JOB.fetch("steps").find { |step| step["id"] == "plan" }.fetch("run")
DECIDED = JOB.fetch("steps").find { |step| step["name"] == "The plan gave its decision" }

def inputs(path) = YAML.safe_load_file(File.join(ROOT, path)).dig("jobs", "changes", "with") || {}

HUB = inputs(".github/workflows/ci.yml")
GO = inputs("templates/ci-go.yml")
SHELL_PATHS = inputs("templates/ci-shell.yml")["paths"].to_s
CONTAINER_PATHS = inputs("templates/ci-container.yml")["paths"].to_s

def git(*args)
  system("git", *args, out: File::NULL, err: File::NULL) || raise("git #{args.join(' ')} failed")
end

def commit(files, message = "change")
  files.each do |path, body|
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, body)
  end
  git("add", "-A")
  git("commit", "-qm", message)
end

# Runs the planner step as GitHub does; returns [passed, the decision it wrote, its output, the files it says no job runs].
def planner(event: "pull_request", paths: "", not_needed: "", not_run: "", before: "")
  File.write("output", "")
  env = { "EVENT" => event, "PATHS" => paths.to_s, "NOT_NEEDED" => not_needed.to_s, "NOT_RUN" => not_run.to_s, "BEFORE" => before,
          "GITHUB_OUTPUT" => "output" }
  out, err, status = Open3.capture3(env, "bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", PLAN)
  written = File.read("output")
  raise "the planner wrote something that is no single line to a value:\n#{written}" unless written.lines.all? { |line| line.match?(/\A(run|untested)=.*\n\z/) }
  untested = written[/^untested=(.*)$/, 1]
  [status.success?, written[/^run=(\w+)$/, 1], out + err, untested && JSON.parse(untested)]
end

# The gate decision and, with it, the changed files the plan says no CI job runs.
def untested(expected_run, expected, **given)
  ok, decision, out, listed = planner(**given)
  raise "planner failed: #{out}" unless ok
  raise "expected run=#{expected_run}, got #{decision.inspect} (#{out.strip})" unless decision == expected_run.to_s
  raise "expected #{expected.inspect} as not run by CI, got #{listed.inspect}\n#{out}" unless listed == expected.map { |path, why| { "path" => path, "why" => why } }
end

def plan(expected, **given)
  ok, actual, out, listed = planner(**given)
  raise "planner failed: #{out}" unless ok
  raise "expected run=#{expected}, got #{actual.inspect} (#{out.strip})" unless actual == expected.to_s
  raise "a plan that decides must also say which changed files no job runs: #{listed.inspect}" unless listed.is_a?(Array)
end

# The plan must fail, name each file in `files` and give no decision.
def unplaced(files, **given)
  ok, actual, out = planner(**given)
  raise "a file no rule places passed the plan (run=#{actual.inspect}):\n#{out}" if ok || actual
  files.each do |file|
    raise "#{file} must be named as a file with no rule:\n#{out}" unless out.include?("::error file=#{file},title=No rule::No rule places this file.")
  end
  raise "only the files with no rule may be named:\n#{out}" unless out.scan("title=No rule::").size == files.size
  raise "the count must be said:\n#{out}" unless out.include?("::error::#{files.size} tracked file(s) that no rule places, so the plan gives no decision.")
end

def repository
  Dir.mktmpdir("ci-changes-") do |dir|
    Dir.chdir(dir) do
      git("init", "--quiet")
      git("config", "user.name", "CI fixture")
      git("config", "user.email", "ci-fixture@example.invalid")
      File.write(".git/info/exclude", "output\n")
      yield
    end
  end
end

# With no paths the gate takes every file that is not documentation and that the caller did not set aside.
repository do
  commit({ "main.go" => "package main\n" }, "root")
  plan(true) # No base commit: run everything.
  %w[schedule workflow_dispatch merge_group].each { |event| plan(true, event: event) }

  commit({ "README.md" => "docs\n", "docs/guide.txt" => "guide\n", "LICENSE" => "MIT\n", "_typos.toml" => "[default]\n",
           ".github/lychee.toml" => "offline = true\n", ".github/.markdownlint-cli2.yaml" => "---\n" })
  plan(false) # Documentation only.
  plan(true, paths: CONTAINER_PATHS) # A container's build context holds its documentation.

  commit({ "pkg/deep/util.go" => "package deep\n" })
  plan(true)
  commit({ ".github/.pre-commit-config.yaml" => "repos: []\n" })
  plan(true) # Lint configuration under .github/ is not documentation.
  commit({ "tools/report.py" => "print()\n" })
  plan(true)
  plan(false, not_needed: "tools/*") # The caller set it aside, in so many words.
  plan(false, not_needed: "  tools/*  \n\n*.cfg\n") # White space is trimmed.
  commit({ "tools/report.py" => "print(1)\n", "pkg/deep/util.go" => "package deep // changed\n" })
  plan(true, not_needed: "tools/*") # One file the gate depends on is enough.

  commit({ ".github/workflows/ci.yml" => "name: CI\n" })
  plan(true, not_needed: "*") # CI definitions always run the gate, whatever the caller set aside.

  git("mv", "tools/report.py", "docs/report.md")
  git("commit", "-qm", "rename into documentation")
  plan(true) # Both sides of a rename count.

  before = `git rev-parse HEAD`.strip
  commit({ "CHANGELOG.md" => "## [Unreleased]\n" })
  plan(false, event: "push", before: before)
  plan(true, event: "push", before: "0" * 40)
  plan(true, event: "push", before: "")

  commit({ "src/\n::add-mask::true\nfile.go" => "unsafe name\n" })
  ok, decision, out, = planner
  raise "unsafe planner output: #{out}" unless ok && decision == "true" && out.lines.none? { |line| line.start_with?("::") }
  commit({ "scripts/run" => "#!/bin/sh\nexit 0\n" })
  plan(true, paths: SHELL_PATHS)
  commit({ "docs/shell.md" => "docs\n" })
  plan(false, paths: SHELL_PATHS)
end

# With paths, every tracked file has to be placed: by paths, by not-needed or as documentation.
repository do
  commit({ "main.go" => "package main\n", "README.md" => "docs\n", "docs/guide.txt" => "guide\n" }, "root")
  commit({ "pkg/deep/util.go" => "package deep\n" })
  plan(true, paths: "  *.go  \n\ngo.mod\n") # `*` crosses `/`; white space is trimmed.
  commit({ "docs/guide.txt" => "more\n" })
  plan(false, paths: "*.go") # Documentation needs no gate and no rule of the caller's.

  # The case that used to answer "not needed": a file the gate was never told about.
  commit({ "Makefile" => "all:\n" })
  unplaced(["Makefile"], paths: "*.go")
  plan(false, paths: "*.go", not_needed: "Makefile")
  plan(true, paths: "*.go\nMakefile")
  commit({ "docs/guide.txt" => "again\n", "tools/gen.py" => "print()\n", "tools/x,y:z.cfg" => "x\n" })
  # Every file is named, not only the changed ones, and a name cannot break out of its annotation.
  unplaced(["Makefile", "tools/gen.py", "tools/x%2Cy%3Az.cfg"], paths: "*.go")
  # The rules are held to on every event, not only when the file changes.
  %w[push schedule workflow_dispatch merge_group].each { |event| unplaced(["Makefile", "tools/gen.py", "tools/x%2Cy%3Az.cfg"], event: event, paths: "*.go") }
  plan(true, event: "schedule", paths: "*.go", not_needed: "Makefile\ntools/*")

  # A file that is removed needs no rule any more, and its removal runs the gate.
  git("rm", "-q", "Makefile")
  git("commit", "-qm", "remove")
  plan(true, paths: "*.go", not_needed: "tools/*")
  commit({ "src/\n::add-mask::true" => "unsafe name\n" })
  ok, decision, out, = planner(paths: "*.go", not_needed: "tools/*")
  raise "a hostile file with no rule must fail without becoming a workflow command:\n#{out}" unless
    !ok && decision.nil? && out.lines.count { |line| line.start_with?("::add-mask") }.zero? && out.include?("::error file=src/%0A%3A%3Aadd-mask%3A%3Atrue,title=No rule::")
end

# BalrogsGate's own scope and the Go template's place every file such a repository holds.
{ "BalrogsGate" => [HUB, `git -C #{ROOT} ls-files`.lines.map(&:chomp)],
  "the Go template" => [GO, %w[go.mod go.sum cmd/tool/main.go internal/x/x_test.go internal/x/testdata/in.json .golangci.yml .github/.golangci.yml
                              .pre-commit-config.yaml .github/.pre-commit-config.yaml .goreleaser.yaml .editorconfig .gitattributes .gitignore
                              .yamllint .github/.yamllint .gitleaks.toml .github/.gitleaks.toml .markdownlint-cli2.yaml lychee.toml
                              .github/CODEOWNERS .github/dependabot.yml .github/workflows/ci.yml LICENSE README.md CHANGELOG.md SECURITY.md]] }.each do |name, (given, files)|
  raise "#{name} must narrow its gate and say what the gate does not depend on" if given["paths"].to_s.empty? || given["not-needed"].to_s.empty?
  repository do
    commit(files.to_h { |file| [file, "x\n"] }, "root")
    ok, _, out = planner(event: "schedule", paths: given["paths"], not_needed: given["not-needed"])
    raise "#{name}: its own rules leave a file unplaced:\n#{out}" unless ok
    commit({ "zz/unknown.cfg" => "x\n" })
    unplaced(["zz/unknown.cfg"], paths: given["paths"], not_needed: given["not-needed"])
  end
end
repository do
  commit({ "main.go" => "package main\n" }, "root")
  commit({ ".github/.golangci.yml" => "version: \"2\"\n" })
  plan(true, paths: GO["paths"], not_needed: GO["not-needed"]) # The linter's configuration under .github/ is the gate's.
  commit({ ".gitignore" => "dist/\n", ".github/dependabot.yml" => "version: 2\n" })
  plan(false, paths: GO["paths"], not_needed: GO["not-needed"])
  %w[modules/tool/go.mod modules/tool/go.sum modules/deep/tool/go.mod].each do |path|
    commit({ path => "dependency\n" })
    plan(true, paths: GO["paths"], not_needed: GO["not-needed"])
  end
  %w[s S sx c m cc cpp cxx h hh hpp hxx f F for f90 syso].each do |extension|
    commit({ "pkg/native.#{extension}" => "native\n" })
    plan(true, paths: GO["paths"], not_needed: GO["not-needed"])
  end
end
repository do
  commit({ "tests/a.rb" => "x\n" }, "root")
  commit({ "reports/private-repositories.md" => "report\n" })
  plan(false, paths: HUB["paths"], not_needed: HUB["not-needed"])
  commit({ "templates/ci-go.yml" => "name: CI\n" })
  plan(true, paths: HUB["paths"], not_needed: HUB["not-needed"])
  commit({ ".gitignore" => "dist/\n" })
  plan(false, paths: HUB["paths"], not_needed: HUB["not-needed"])
end

# A gate that runs proves nothing about a file it cannot run: on a pull request the plan names those.
PLAY = "a play that needs a node"
repository do
  commit({ "main.go" => "package main\n", ".github/workflows/ci.yml" => "on:\n  pull_request:\n  push:\n" }, "root")
  commit({ "pkg/util.go" => "package pkg\n" })
  untested(true, [])
  commit({ "playbooks/deploy.yml" => "- hosts: all\n", "pkg/util.go" => "package pkg // changed\n" })
  untested(true, [])
  untested(true, [["playbooks/deploy.yml", PLAY]], not_run: "playbooks/*   #{PLAY}  \n\nlychee.toml read by the nightly run\n")
  untested(true, [["playbooks/deploy.yml", "the caller lists it as a file no CI job runs"]], not_run: "playbooks/*")
  # The first pattern that matches gives the reason.
  untested(true, [["playbooks/deploy.yml", "the first"]], not_run: "playbooks/deploy.yml the first\nplaybooks/* the second")
  # The gate is not let off for a file CI cannot run, and with paths set such a file has its rule.
  untested(true, [["playbooks/deploy.yml", PLAY]], paths: "*.go", not_run: "playbooks/* #{PLAY}")
  unplaced(["playbooks/deploy.yml"], paths: "*.go")
  # Only a pull request has checks that could be misread: nothing is listed on any other event.
  before = `git rev-parse HEAD^`.strip
  untested(true, [], event: "push", before: before, not_run: "playbooks/* #{PLAY}")
  untested(true, [], event: "schedule", not_run: "playbooks/* #{PLAY}")

  # A workflow that does not start on a pull request is not run by one. A reusable one is the caller's to list.
  commit({ ".github/workflows/release.yml" => "on:\n  push:\n    tags:\n      - v*\n", ".github/workflows/links.yml" => "on:\n  schedule:\n    - cron: \"1 1 * * *\"\n  workflow_dispatch:\n",
           ".github/workflows/one.yaml" => "on: push\n", ".github/workflows/list.yml" => "on: [push, pull_request]\n",
           ".github/workflows/ci.yml" => "on:\n  pull_request:\n  push:\n  merge_group:\n", ".github/workflows/target.yml" => "on: pull_request_target\n",
           ".github/workflows/reusable-x.yml" => "on:\n  workflow_call:\n", ".github/workflows/none.yml" => "name: x\n",
           ".github/workflows/broken.yml" => "on: [\n", ".github/workflows/notes.md" => "# notes\n" })
  untested(true, [[".github/workflows/broken.yml", "its triggers cannot be read"],
                  [".github/workflows/links.yml", "it starts on schedule workflow_dispatch and not on a pull request"],
                  [".github/workflows/none.yml", "it starts on nothing and not on a pull request"],
                  [".github/workflows/one.yaml", "it starts on push and not on a pull request"],
                  [".github/workflows/release.yml", "it starts on push and not on a pull request"]])
  # The caller's word comes before the triggers, for a reusable workflow nothing calls and for one that does run.
  untested(true, [[".github/workflows/broken.yml", "its triggers cannot be read"], [".github/workflows/links.yml", "the nightly check"],
                  [".github/workflows/none.yml", "it starts on nothing and not on a pull request"],
                  [".github/workflows/one.yaml", "it starts on push and not on a pull request"],
                  [".github/workflows/release.yml", "it starts on push and not on a pull request"],
                  [".github/workflows/reusable-x.yml", "no job here calls it"]],
           not_run: ".github/workflows/links.yml the nightly check\n.github/workflows/reusable-x.yml no job here calls it")
  git("rm", "-q", ".github/workflows/release.yml")
  git("commit", "-qm", "remove a workflow")
  untested(true, []) # A workflow that is gone has nothing left to run.
  commit({ "src/\n::add-mask::true" => "unsafe name\n" })
  ok, _, out, listed = planner(not_run: "src/* cannot be run")
  raise "a hostile file name must be listed as data and never become a workflow command:\n#{out}" unless
    ok && listed == [{ "path" => "src/\n::add-mask::true", "why" => "cannot be run" }] && out.lines.none? { |line| line.start_with?("::") }
end
# BalrogsGate names nothing that its own CI cannot run, so everything has to be run: a reusable workflow is called by a job
# here, or a test runs it from its first step to its last. A caller template is held to its calls by tests/templates.rb.
WHOLE_RUNS = { "reusable-release-image.yml" => "release-image-registry.rb", "reusable-update.yml" => "update-run.rb", "reusable-release.yml" => "controller-run.rb", "reusable-rules.yml" => "controller-run.rb" }.freeze
flows = Dir[File.join(ROOT, ".github/workflows/*.yml")]
called = flows.flat_map { |file| File.read(file).scan(%r{uses: \./\.github/workflows/(reusable-[\w-]+\.yml)}).flatten }.uniq
idle = flows.map { |file| File.basename(file) }.grep(/\Areusable-/) - called - WHOLE_RUNS.keys
raise "nothing runs these: call them in a job, run them whole in a test, or name them in not-run: #{idle}" unless idle.empty?
WHOLE_RUNS.each { |flow, test| raise "#{test} does not run #{flow}" unless File.read(File.join(__dir__, test)).include?(flow) }
repository do
  commit(`git -C #{ROOT} ls-files`.lines.map(&:chomp).to_h { |file| [file, File.read(File.join(ROOT, file))] }, "root")
  # The Go gate and the release workflow are called by jobs here, on the stand-in module, so neither is named.
  commit({ "templates/ci-go.yml" => "name: CI\n", ".github/workflows/reusable-rules.yml" => "on:\n  workflow_call:\n", "tests/changes.rb" => "# changed\n",
           ".github/workflows/reusable-go.yml" => "on:\n  workflow_call:\n", ".github/workflows/reusable-release-version.yml" => "on:\n  workflow_call:\n",
           ".github/workflows/reusable-changes.yml" => "on:\n  workflow_call:\n", "docs/secure-release.md" => "# changed\n" })
  ok, decision, out, listed = planner(paths: HUB["paths"], not_needed: HUB["not-needed"])
  raise "BalrogsGate's own plan failed:\n#{out}" unless ok && decision == "true"
  raise "BalrogsGate has a file that no job of its CI runs: #{listed}" unless listed == [] && !HUB.key?("not-run")
end

# The job fails when it ends without a decision, whichever planner ran.
raise "the decision must be read from whichever planner ran" unless DECIDED.dig("env", "RUN") == "${{ steps.ansible-plan.outputs.run || steps.plan.outputs.run }}"
raise "the decision must be the plan job's last word" unless JOB["steps"].last == DECIDED
raise "the list of untested files must be read from whichever planner ran" unless
  DECIDED.dig("env", "UNTESTED") == "${{ steps.ansible-plan.outputs.untested || steps.plan.outputs.untested }}"
{ "true" => true, "false" => true, "" => false, "True" => false, "maybe" => false, "true\nfalse" => false }.each do |decision, passes|
  out, err, status = Open3.capture3({ "RUN" => decision, "UNTESTED" => "[]" }, "bash", "-e", "-c", DECIDED.fetch("run"))
  raise "a plan that said #{decision.inspect} must #{passes ? 'pass' : 'fail'}: #{out}#{err}" unless status.success? == passes
  raise "a plan with no decision must say so: #{out}" unless passes || out.include?("::error::The plan ended without saying whether the technology gate is needed.")
end
{ "[]" => true, '[{"path":"a","why":"b"}]' => true, "" => false, "{}" => false, "not JSON" => false, "null" => false }.each do |listed, passes|
  out, err, status = Open3.capture3({ "RUN" => "true", "UNTESTED" => listed }, "bash", "-e", "-c", DECIDED.fetch("run"))
  raise "a plan that listed #{listed.inspect} must #{passes ? 'pass' : 'fail'}: #{out}#{err}" unless status.success? == passes
  raise "a plan with no list must say so: #{out}" unless passes || out.include?("::error::The plan ended without saying which changed files no CI job runs.")
end
puts "changes: ok"
