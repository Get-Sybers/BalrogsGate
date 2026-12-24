# Behaviour of the reusable change planner (.github/workflows/reusable-changes.yml):
# what runs the gate, what does not, and that a file no rule places fails the plan.
require "fileutils"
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

# Runs the planner step as GitHub does; returns [passed, the decision it wrote, its output].
def planner(event: "pull_request", paths: "", not_needed: "", before: "")
  File.write("output", "")
  env = { "EVENT" => event, "PATHS" => paths.to_s, "NOT_NEEDED" => not_needed.to_s, "BEFORE" => before, "GITHUB_OUTPUT" => "output" }
  out, err, status = Open3.capture3(env, "bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", PLAN)
  [status.success?, File.read("output")[/^run=(\w+)$/, 1], out + err]
end

def plan(expected, **given)
  ok, actual, out = planner(**given)
  raise "planner failed: #{out}" unless ok
  raise "expected run=#{expected}, got #{actual.inspect} (#{out.strip})" unless actual == expected.to_s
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
  ok, decision, out = planner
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
  ok, decision, out = planner(paths: "*.go", not_needed: "tools/*")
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

# The job fails when it ends without a decision, whichever planner ran.
raise "the decision must be read from whichever planner ran" unless DECIDED.dig("env", "RUN") == "${{ steps.ansible-plan.outputs.run || steps.plan.outputs.run }}"
raise "the decision must be the plan job's last word" unless JOB["steps"].last == DECIDED
{ "true" => true, "false" => true, "" => false, "True" => false, "maybe" => false, "true\nfalse" => false }.each do |decision, passes|
  out, err, status = Open3.capture3({ "RUN" => decision }, "bash", "-e", "-c", DECIDED.fetch("run"))
  raise "a plan that said #{decision.inspect} must #{passes ? 'pass' : 'fail'}: #{out}#{err}" unless status.success? == passes
  raise "a plan with no decision must say so: #{out}" unless passes || out.include?("::error::The plan ended without saying whether the technology gate is needed.")
end
puts "changes: ok"
