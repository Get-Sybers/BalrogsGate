# Behaviour of the reusable change planner (.github/workflows/reusable-changes.yml).
require "fileutils"
require "open3"
require "tmpdir"
require "yaml"

ROOT = File.expand_path("..", __dir__)
PLAN = YAML.safe_load_file(File.join(ROOT, ".github/workflows/reusable-changes.yml"))
  .dig("jobs", "plan", "steps").find { |step| step["id"] == "plan" }.fetch("run")
HUB_PATHS = YAML.safe_load_file(File.join(ROOT, ".github/workflows/ci.yml"))
  .dig("jobs", "changes", "with", "paths")
GO_PATHS = YAML.safe_load_file(File.join(ROOT, "templates/ci-go.yml"))
  .dig("jobs", "changes", "with", "paths")
SHELL_PATHS = YAML.safe_load_file(File.join(ROOT, "templates/ci-shell.yml"))
  .dig("jobs", "changes", "with", "paths").to_s
CONTAINER_PATHS = YAML.safe_load_file(File.join(ROOT, "templates/ci-container.yml"))
  .dig("jobs", "changes", "with", "paths").to_s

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

def plan(expected, event: "pull_request", paths: "", before: "")
  File.write("output", "")
  env = { "EVENT" => event, "PATHS" => paths, "BEFORE" => before, "GITHUB_OUTPUT" => "output" }
  out, err, status = Open3.capture3(env, "bash", "-e", "-o", "pipefail", "-c", PLAN)
  raise "planner failed: #{out}#{err}" unless status.success?
  actual = File.read("output")[/^run=(\w+)$/, 1]
  raise "expected run=#{expected}, got #{actual.inspect} (#{out.strip})" unless actual == expected.to_s
end

Dir.mktmpdir("ci-changes-") do |dir|
  Dir.chdir(dir) do
    git("init", "--quiet")
    git("config", "user.name", "CI fixture")
    git("config", "user.email", "ci-fixture@example.invalid")
    File.write(".git/info/exclude", "output\n")

    commit({ "main.go" => "package main\n" }, "root")
    plan(true) # No base commit: run everything.
    %w[schedule workflow_dispatch merge_group].each { |event| plan(true, event: event) }

    commit({ "README.md" => "docs\n", "docs/guide.txt" => "guide\n", "LICENSE" => "MIT\n", "_typos.toml" => "[default]\n",
             ".github/lychee.toml" => "offline = true\n", ".github/.markdownlint-cli2.yaml" => "---\n" })
    plan(false) # Documentation only: skip the gate by default.
    plan(false, paths: "*.go\ngo.mod")
    plan(true, paths: CONTAINER_PATHS)

    commit({ "pkg/deep/util.go" => "package deep\n" })
    plan(true)
    plan(true, paths: "  *.go  \n\ngo.mod\n") # `*` crosses `/`; whitespace is trimmed.
    plan(false, paths: "bin/*\n*.sh")

    commit({ ".github/.pre-commit-config.yaml" => "repos: []\n" })
    plan(true) # Lint configuration under .github/ is not documentation.

    commit({ "tools/report.py" => "print()\n" })
    plan(true) # Not documentation.
    plan(false, paths: "*.go")

    commit({ ".github/workflows/ci.yml" => "name: CI\n" })
    plan(true, paths: "*.go") # CI definitions always run the gate.

    git("mv", "pkg/deep/util.go", "docs/util.md")
    git("commit", "-qm", "rename out of scope")
    plan(true, paths: "*.go") # Both sides of a rename count.

    before = `git rev-parse HEAD`.strip
    commit({ "CHANGELOG.md" => "## [Unreleased]\n" })
    plan(false, event: "push", before: before)
    plan(true, event: "push", before: "0" * 40)
    plan(true, event: "push", before: "")

    commit({ "reports/private-repositories.md" => "report\n" })
    plan(false, paths: HUB_PATHS)
    commit({ "templates/ci-go.yml" => "name: CI\n" })
    plan(true, paths: HUB_PATHS)

    %w[modules/tool/go.mod modules/tool/go.sum modules/deep/tool/go.mod].each do |path|
      commit({ path => "dependency\n" })
      plan(true, paths: GO_PATHS)
    end
    %w[s S sx c m cc cpp cxx h hh hpp hxx f F for f90 syso].each do |extension|
      commit({ "pkg/native.#{extension}" => "native\n" })
      plan(true, paths: GO_PATHS)
    end
    commit({ "src/\n::add-mask::true\nfile.go" => "unsafe name\n" })
    File.write("output", "")
    out, err, status = Open3.capture3({ "EVENT" => "pull_request", "PATHS" => "*.go", "BEFORE" => "", "GITHUB_OUTPUT" => "output" },
                                     "bash", "-e", "-o", "pipefail", "-c", PLAN)
    raise "unsafe planner output: #{out}#{err}" unless status.success? && !out.lines.any? { |line| line.start_with?("::") } &&
      File.read("output") == "run=true\n"
    commit({ "scripts/run" => "#!/bin/sh\nexit 0\n" })
    plan(true, paths: SHELL_PATHS)
    commit({ "docs/shell.md" => "docs\n" })
    plan(false, paths: SHELL_PATHS)
  end
end
puts "changes: ok"
