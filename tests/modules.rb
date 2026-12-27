# The plan names the modules a change touches (reusable-changes.yml, `modules`): found from the files, wider in
# doubt, and never named by what a file is called to a workflow command.
require "fileutils"
require "json"
require "open3"
require "tmpdir"
require "yaml"

ROOT = File.expand_path("..", __dir__)
WORKFLOW = YAML.safe_load_file(File.join(ROOT, ".github/workflows/reusable-changes.yml"))
JOB = WORKFLOW.dig("jobs", "plan")
STEP = JOB["steps"].find { |step| step["id"] == "modules" }
def fail!(message) = raise(message)

%w[modules present].each do |name|
  fail!("#{name} is no output of the job") unless JOB.dig("outputs", name) == "${{ steps.modules.outputs.#{name} }}"
  fail!("#{name} is no output of the workflow") unless (WORKFLOW["on"] || WORKFLOW[true]).dig("workflow_call", "outputs", name, "value") == "${{ jobs.plan.outputs.#{name} }}"
end
# Both steps of the plan call the same files documentation.
listed = JOB["steps"].map { |step| step["run"].to_s[/^documentation\(\) \{\n.*?^\}/m] }.compact
fail!("the two steps of the plan differ in what documentation is") unless listed.size == 2 && listed.uniq.size == 1

def git(*args) = system("git", *args, out: File::NULL, err: File::NULL) || raise("git #{args.join(' ')} failed")

def commit(files, gone: [])
  files.each do |path, body|
    FileUtils.mkdir_p(File.dirname(path))
    File.write(path, body)
  end
  gone.each { |path| git("rm", "-q", path) }
  git("add", "-A")
  git("commit", "-qm", "change")
end

# Runs the step as GitHub does; returns [the modules touched, the modules there, what it printed].
def named(event: "pull_request", before: "")
  File.write(".git/output", "")
  env = { "EVENT" => event, "BEFORE" => before, "GITHUB_OUTPUT" => ".git/output", "GITHUB_STEP_SUMMARY" => File::NULL }
  out, status = Open3.capture2e(env, "bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", STEP["run"])
  fail!("the step failed:\n#{out}") unless status.success?
  written = File.readlines(".git/output", chomp: true).to_h { |line| line.split("=", 2) }
  fail!("it wrote something else: #{written}") unless written.keys.sort == %w[modules present]
  [JSON.parse(written["modules"]), JSON.parse(written["present"]), out]
end

# A repository with these files, and then for each change what it touches.
def repository(files, present, changes = {})
  Dir.mktmpdir("modules-") do |dir|
    Dir.chdir(dir) do
      git("init", "-q")
      git("config", "user.name", "t")
      git("config", "user.email", "t@example.invalid")
      commit(files)
      touched, there, out = named
      fail!("without a base every module is checked: #{touched}\n#{out}") unless touched == present && there == present
      changes.each do |path, expected|
        commit({ path => "#{path} #{rand}\n" })
        touched, there, out = named
        fail!("#{path}: expected #{expected}, got #{touched}\n#{out}") unless touched == expected && there == present
      end
      yield if block_given?
    end
  end
end

BOTH = %w[go ansible].freeze
GO = { "go.mod" => "module m\n", "main.go" => "package main\n" }.freeze
COLLECTION = { "galaxy.yml" => "name: c\n", "roles/a/tasks/main.yml" => "---\n" }.freeze
under = ->(folder, files) { files.to_h { |path, body| ["#{folder}/#{path}", body] } }

# One module at the root: all it can read is its own. What the first stages read touches none, and what everything
# hangs on touches it.
repository(GO, %w[go], {
  "pkg/a.go" => %w[go], "go.sum" => %w[go], "pkg/testdata/in.json" => %w[go], "assets/page.html" => %w[go], ".golangci.yml" => %w[go],
  ".github/.golangci.yml" => %w[go], "README.md" => [], "docs/guide.txt" => [], ".gitignore" => [], ".github/dependabot.yml" => [],
  ".github/zizmor.yml" => [], ".github/rulesets/main.json" => [], ".github/workflows/ci.yml" => %w[go], ".github/.pre-commit-config.yaml" => %w[go]
}) do
  commit({ "README.md" => "x\n", "pkg/a.go" => "package a\n" })
  fail!("one file is enough") unless named.first == %w[go]
  # Both sides of a rename count, and a file that is gone does.
  git("mv", "pkg/a.go", "docs/a.md")
  git("commit", "-qm", "rename")
  fail!("a Go file that became documentation touches Go") unless named.first == %w[go]
  before = `git rev-parse HEAD`.strip
  commit({ "docs/b.md" => "x\n" })
  fail!("a push is compared with what was there before it") unless named(event: "push", before: before).first == []
  ["", "0" * 40, "f" * 40].each { |base| fail!("a push without a base checks everything") unless named(event: "push", before: base).first == %w[go] }
  %w[schedule workflow_dispatch merge_group].each { |event| fail!("#{event} checks everything") unless named(event: event).first == %w[go] }
end

# Two languages, one below the other's folder. Each has its own files, and YAML anywhere is read by ansible-lint.
repository(GO.merge(under.call("ansible", COLLECTION)), BOTH, {
  "main.go" => %w[go], "ansible/roles/a/tasks/main.yml" => %w[ansible], "ansible/plugins/x.py" => %w[ansible], "ansible/README.md" => [],
  "site.yml" => BOTH, "data.txt" => %w[go], "requirements.txt" => BOTH, ".ansible-lint" => BOTH, ".github/workflows/ci.yml" => BOTH
})
repository(COLLECTION.merge(under.call("tools/x", GO)), BOTH, {
  "roles/a/tasks/main.yml" => %w[ansible], "plugins/x.py" => %w[ansible], "tools/x/main.go" => BOTH, "tools/x/data.txt" => BOTH
})
# Side by side, a file that lies in neither is one no rule knows, and doubt checks everything.
repository(under.call("a", GO).merge(under.call("b", COLLECTION)), BOTH, {
  "a/main.go" => %w[go], "b/plugins/x.py" => %w[ansible], "scripts/x.py" => BOTH, "Makefile" => BOTH, "ab/main.go" => BOTH, "play.yml" => %w[ansible]
})
# A repository without a module has none to check, whatever changes, and a new one is found with its first commit.
repository({ "README.md" => "x\n" }, [], { "x.py" => [] }) do
  commit(under.call("tool", GO))
  touched, there, = named
  fail!("a new module was not found: #{touched} of #{there}") unless touched == %w[go] && there == %w[go]
  commit({ "x.py" => "y\n" }, gone: %w[tool/go.mod tool/main.go])
  fail!("a module that is gone is not checked") unless named.first(2) == [[], []]
end
# Other people's modules and test data are none of the repository's.
repository(%w[testdata vendor third_party a/node_modules].map { |folder| under.call("#{folder}/x", GO.merge(COLLECTION)) }.reduce(:merge), [])

# What a Go file embeds is part of its module, documentation too.
repository(GO.merge("page.go" => "package main\n\nimport _ \"embed\"\n\n//go:embed README.md\nvar page string\n"), %w[go], { "README.md" => %w[go], "docs/x.md" => %w[go] })
repository(under.call("[a]", GO.merge("page.go" => "//go:embed x\npackage main\n")).merge(under.call("a", GO)), %w[go], { "a/README.md" => [], "[a]/README.md" => %w[go], "README.md" => [] })

# File names come from the change under test: none may become a workflow command or a line of the output.
repository(under.call("a", GO), %w[go]) do
  commit({ "src/\n::add-mask::x\nmodules=[]" => "x\n" })
  touched, _, out = named
  fail!("a hostile name passed for a command:\n#{out}") if out.lines.any? { |line| line.start_with?("::") } || touched != %w[go]
end
puts "modules: ok"
