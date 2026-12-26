# Native Go gate (modules, toolchain, lint, test) and Go release ancestry and attestation safeguards.
require "fileutils"
require "json"
require "open3"
require "tmpdir"
require "yaml"

ROOT = File.expand_path("..", __dir__)

def load_workflow(path)
  YAML.safe_load_file(File.join(ROOT, path))
end

def fail!(message) = raise(message)

go_workflow = load_workflow(".github/workflows/reusable-go.yml")
jobs = go_workflow.fetch("jobs")
step = ->(job, name) { jobs.dig(job, "steps").find { |item| item["name"].to_s.start_with?(name) } || fail!("#{job}: missing step #{name}") }

# Native: the gate runs the Go toolchain itself; callers need no Makefile or go.work.
text = File.read(File.join(ROOT, ".github/workflows/reusable-go.yml"))
fail!("reusable-go.yml: the Go gate must not run make") if text.match?(/^\s*(run: |)make\b/) || text.include?("make conform")
fail!("reusable-go.yml: the Go gate must not require go.work") if text.include?("hashFiles('go.work')")

%w[lint test vuln].each do |job|
  fail!("reusable-go.yml: #{job} must use the installed Go toolchain") unless jobs.dig(job, "env", "GOTOOLCHAIN") == "local"
  fail!("reusable-go.yml: #{job} must build each module on its own") unless jobs.dig(job, "env", "GOWORK") == "off"
  fail!("reusable-go.yml: #{job} must run in each module's directory") unless jobs.dig(job, "defaults", "run", "working-directory") == "${{ matrix.module }}"
  fail!("reusable-go.yml: #{job} must run every discovered module") unless
    jobs.dig(job, "strategy", "matrix", "module") == "${{ fromJSON(needs.modules.outputs.modules) }}"
  setup = jobs.dig(job, "steps").find { |item| item["uses"].to_s.start_with?("actions/setup-go@") }
  fail!("reusable-go.yml: #{job} must take Go from the module's go.mod") unless setup.dig("with", "go-version-file") == "${{ matrix.module }}/go.mod"
end
{ "lint" => "Install golangci-lint", "vuln" => "Install govulncheck" }.each do |job, name|
  install = step.call(job, name)
  fail!("reusable-go.yml: #{name} must allow automatic Go toolchains") unless install.dig("env", "GOTOOLCHAIN") == "auto"
  fail!("reusable-go.yml: #{name} must use go install") unless install["run"].include?("go install ")
end
fail!("reusable-go.yml: golangci-lint must come from the caller pre-commit pin") unless
  step.call("lint", "Install golangci-lint")["run"].include?('select(.repo == "https://github.com/golangci/golangci-lint")')
{ "gofmt" => "gofmt -l", "go vet" => 'go vet "${flags[@]}" ./...', "go mod tidy" => "go mod tidy -diff",
  "golangci-lint" => 'golangci-lint run "${config[@]}" ./...' }.each do |name, command|
  fail!("reusable-go.yml: lint must run #{command}") unless step.call("lint", name)["run"].include?(command)
end
fail!("reusable-go.yml: golangci-lint must verify its config") unless step.call("lint", "golangci-lint")["run"].include?('golangci-lint config verify "${config[@]}"')
fail!("reusable-go.yml: tests must be uncached and shuffled") unless step.call("test", "Test")["run"] == "go test -count=1 -shuffle=on -cover ./..."
fail!("reusable-go.yml: test must cover every platform") unless jobs.dig("test", "strategy", "matrix", "os") == "${{ fromJSON(inputs.platforms) }}"

# Discovery: every tracked go.mod outside testdata/vendor, root included, safe names only.
find = step.call("modules", "Every tracked go.mod")["run"]
Dir.mktmpdir("go-modules-") do |dir|
  run = lambda do |files|
    FileUtils.rm_rf(dir)
    FileUtils.mkdir_p(dir)
    files.each do |path|
      FileUtils.mkdir_p(File.join(dir, File.dirname(path)))
      File.write(File.join(dir, path), "module example\n")
    end
    system("git", "init", "-q", dir, exception: true)
    system("git", "-C", dir, "add", "-A", exception: true)
    output = File.join(dir, ".output")
    _, _, status = Open3.capture3({ "GITHUB_OUTPUT" => output }, "bash", "-e", "-o", "pipefail", "-c", find, chdir: dir)
    status.success? ? JSON.parse(File.read(output)[/^modules=(.*)$/, 1]) : nil
  end
  found = run.call(%w[go.mod go/go.mod go/l1physical/go.mod pkg/testdata/go.mod vendor/x/go.mod third_party/y/go.mod])
  fail!("module discovery found #{found.inspect}") unless found&.sort == %w[. go go/l1physical]
  fail!("a repository without go.mod passed") unless run.call(%w[README.md]).nil?
  fail!("an unsafe module directory was accepted") unless run.call(["bad dir/go.mod"]).nil?
end

# What a caller asks for beside the defaults reaches a step as data, never as script text.
inputs = (go_workflow["on"] || go_workflow[true]).dig("workflow_call", "inputs")
{ "vet-flags" => "string", "tags" => "string", "cross" => "string", "get-accessors" => "boolean" }.each do |name, type|
  fail!("reusable-go.yml: input #{name} must be a #{type} that is off by default") unless
    inputs.dig(name, "type") == type && [false, ""].include?(inputs.dig(name, "default"))
end
jobs.each do |id, job|
  job.fetch("steps").each do |item|
    fail!("reusable-go.yml: #{id}: an input must reach a script through env") if item["run"].to_s.include?("${{")
  end
end
fail!("reusable-go.yml: build-tag sets must be vetted, built and tested") unless
  ["go vet", "go build -tags", "go test -count=1 -shuffle=on -cover -tags"].all? { |command| step.call("test", "Vet, build and test with each build-tag set")["run"].include?(command) }
fail!("reusable-go.yml: other platforms must be built with cgo off") unless
  step.call("test", "Build for each other platform")["run"].include?('CGO_ENABLED=0 GOOS="${pair%/*}" GOARCH="${pair#*/}" go build ./...')
{ "Vet, build and test with each build-tag set" => "inputs.tags != ''", "Build for each other platform" => "inputs.cross != ''" }.each do |name, condition|
  fail!("reusable-go.yml: #{name} must run whenever the caller asked for it") unless step.call("test", name)["if"] == condition
end

# Runs one step's script in a fresh repository holding the given files; returns [success, output].
def run_go_step(script, files, env: {}, chdir: ".", commit: true, config: {})
  Dir.mktmpdir("go-step-") do |dir|
    files.each do |path, body|
      FileUtils.mkdir_p(File.join(dir, File.dirname(path)))
      File.write(File.join(dir, path), body)
    end
    system("git", "init", "-q", dir, exception: true)
    config.each { |key, value| system("git", "-C", dir, "config", key, value, exception: true) }
    system("git", "-C", dir, "add", "-A", err: File::NULL, exception: true)
    system("git", "-C", dir, "-c", "user.name=t", "-c", "user.email=t@example.invalid", "commit", "-q", "-m", "t", exception: true) if commit
    full = { "GITHUB_REPOSITORY" => "Owner/Repo", "GOTOOLCHAIN" => "local", "GOWORK" => "off", "GOFLAGS" => "-mod=mod",
             "GITHUB_STEP_SUMMARY" => File::NULL, "MODULE" => chdir, "GET_ACCESSORS" => "false" }.merge(env)
    out, err, status = Open3.capture3(full, "bash", "--noprofile", "--norc", "-e", "-o", "pipefail", "-c", script, chdir: File.join(dir, chdir))
    [status.success?, out + err]
  end
end

# The inputs: a malformed one fails in the first job, before anything is built.
shape = step.call("modules", "The inputs are well-formed")["run"]
well = ->(env) { run_go_step(shape, {}, env: { "VET_FLAGS" => "", "TAGS" => "", "CROSS" => "" }.merge(env), commit: false) }
fail!("inputs: none given was rejected") unless well.call({}).first
fail!("inputs: well-formed ones were rejected") unless
  well.call("VET_FLAGS" => "-unsafeptr=false -copylocks", "TAGS" => "slow integration,fuse", "CROSS" => "windows/amd64 darwin/arm64").first
{ "CROSS" => ["windows", "windows/amd64;id", "Windows/amd64"], "TAGS" => ["slow;id", "a,,b", "$(id)"], "VET_FLAGS" => ["unsafeptr", "-x;id"] }.each do |name, values|
  values.each do |value|
    ok, out = well.call(name => value)
    fail!("inputs: #{name}=#{value.inspect} was accepted") if ok || !out.include?("::error::")
  end
end

# golangci-lint runs once without a tag and once with each set, or nobody lints what lies behind a tag.
linter = step.call("lint", "golangci-lint (.golangci.yml, config verified)")
fail!("reusable-go.yml: the linter must get the build-tag sets through env") unless linter.dig("env", "TAGS") == "${{ inputs.tags }}"
Dir.mktmpdir("linter-") do |bin|
  File.write(File.join(bin, "golangci-lint"), "#!/usr/bin/env bash\necho \"called: $*\"\n[[ \"$*\" != *\"$FAILS\"* ]]\n")
  File.chmod(0o755, File.join(bin, "golangci-lint"))
  run = ->(tags, fails = "never") { run_go_step(linter["run"], { "x.go" => "package x\n" }, commit: false, env: { "PATH" => "#{bin}:#{ENV.fetch('PATH')}", "TAGS" => tags, "FAILS" => fails, "GITHUB_WORKSPACE" => "/nowhere" }) }
  calls = ->(out) { out.lines.grep(/^called: /).map { |line| line.delete_prefix("called: ").strip } }
  ok, out = run.call("")
  fail!("lint: without tags: #{out}") unless ok && calls.call(out) == ["config verify", "run ./..."]
  ok, out = run.call("slow integration,fuse")
  fail!("lint: with tags: #{out}") unless ok && calls.call(out) == ["config verify", "run ./...", "run --build-tags slow ./...", "run --build-tags integration,fuse ./..."]
  ok, = run.call("slow", "--build-tags slow")
  fail!("lint: a finding behind a build tag must fail") if ok
end

# Structure: the Go standard's rules over one module's own directory.
structure = step.call("lint", "Structure of the module")["run"]
MOD = "module github.com/Owner/Repo\n\ngo 1.22\n"
LIB = "package lib\n\n// Name returns a name.\nfunc Name() string { return \"n\" }\n"
LIB_TEST = "package lib\n\nimport \"testing\"\n\nfunc TestName(t *testing.T) {\n\tif Name() != \"n\" {\n\t\tt.Fatal(Name())\n\t}\n}\n"
GOOD = { "go.mod" => MOD, "lib.go" => LIB, "lib_test.go" => LIB_TEST }.freeze
ok, out = run_go_step(structure, GOOD)
fail!("structure: a sound module was rejected: #{out}") unless ok && !out.include?("Backlog")
{ "a module path half in lower case" => [GOOD.merge("go.mod" => MOD.sub("Owner/Repo", "owner/Repo")), "it has to be github.com/Owner/Repo:"],
  "a module path that names another repository" => [GOOD.merge("go.mod" => MOD.sub("Repo", "Other")), "it has to be github.com/Owner/Repo:"],
  "a replace that points at a directory" => [GOOD.merge("go.mod" => "#{MOD}\nreplace example.com/x => ../x\n"), "a replace that points at a directory"],
  "an assertion library" => [GOOD.merge("go.mod" => "#{MOD}\nrequire github.com/stretchr/testify v1.9.0\n"), "a third-party assertion library is required directly (github.com/stretchr/testify)"],
  "a Get accessor" => [GOOD.merge("get.go" => "package lib\n\n// GetName returns a name.\nfunc GetName() string { return Name() }\n"), "exported Get names"],
  "a Get method" => [GOOD.merge("get.go" => "package lib\n\ntype T struct{}\n\n// GetName returns a name.\nfunc (t *T) GetName() string { return Name() }\n"), "exported Get names"],
  "a file kept twice" => [GOOD.merge("docs/a.txt" => "same\n", "docs/b.txt" => "same\n"), "byte-identical files in two places"],
  "a file kept twice beside equal test data" => [GOOD.merge("a.txt" => "same\n", "b/c.txt" => "same\n", "testdata/d.txt" => "same\n"), "a.txt  b/c.txt\n"] }.each do |name, (files, message)|
  ok, out = run_go_step(structure, files)
  fail!("structure: #{name} was accepted") if ok
  fail!("structure: #{name} must be named: #{out}") unless out.include?("::error title=Go structure::") && out.include?(message)
end
ok, out = run_go_step(structure, GOOD.merge("get.go" => "package lib\n\n// GetName returns a name.\nfunc GetName() string { return Name() }\n"), env: { "GET_ACCESSORS" => "true" })
fail!("structure: Get names must pass where the caller declared an API mirror: #{out}") unless ok
ok, out = run_go_step(structure, GOOD.merge("lib_test.go" => "#{LIB_TEST}\n// GetHelper is test code.\nfunc GetHelper() {}\n"))
fail!("structure: a Get name in a test file is not an accessor: #{out}") unless ok
ok, out = run_go_step(structure, GOOD.merge("a.txt" => "", "b.txt" => ""))
fail!("structure: empty files are not copies of each other: #{out}") unless ok
# The Go standard writes a module path in lower case, whatever the repository's name on GitHub.
ok, out = run_go_step(structure, GOOD.merge("go.mod" => MOD.sub("Owner/Repo", "owner/repo")))
fail!("structure: a module path in lower case was rejected: #{out}") unless ok
# From the second major version on, Go wants that version at the end of the path, and never /v0, /v1 or a leading zero.
["Owner/Repo/v2", "Owner/Repo/v3", "Owner/Repo/v12", "owner/repo/v2"].each do |path|
  ok, out = run_go_step(structure, GOOD.merge("go.mod" => MOD.sub("Owner/Repo", path)))
  fail!("structure: the module path #{path} was rejected: #{out}") unless ok
end
["Owner/Repo/v1", "Owner/Repo/v0", "Owner/Repo/v02", "Owner/Repo/v2/v3", "Owner/Repo/version2", "Owner/Other/v2"].each do |path|
  ok, out = run_go_step(structure, GOOD.merge("go.mod" => MOD.sub("Owner/Repo", path)))
  fail!("structure: the module path #{path} was accepted") if ok || !out.include?("it has to be github.com/Owner/Repo:")
end
# Two test cases may well expect the same output, and vendored code is not ours to change.
ok, out = run_go_step(structure, GOOD.merge("testdata/a.golden" => "same\n", "x/testdata/b.golden" => "same\n", "vendor/y/LICENSE" => "same\n", "third_party/z.txt" => "same\n"))
fail!("structure: equal test data was taken for a file kept twice: #{out}") unless ok
# Modules side by side in one repository may well have the same dependencies.
ok, out = run_go_step(structure, GOOD.merge("a/go.mod" => MOD.sub("Repo", "Repo/a"), "a/go.sum" => "same\n", "b/go.mod" => MOD.sub("Repo", "Repo/b"), "b/go.sum" => "same\n"))
fail!("structure: the equal go.sum of two modules was taken for a file kept twice: #{out}") unless ok
# A module in a directory carries the directory in its path, and is judged on its own files alone.
nested = { "LICENSE" => "same\n", "sub/LICENSE" => "same\n", "sub/go.mod" => MOD.sub("Repo", "Repo/sub"), "sub/lib.go" => LIB, "sub/lib_test.go" => LIB_TEST }
ok, out = run_go_step(structure, nested, chdir: "sub")
fail!("structure: a module in a directory was rejected: #{out}") unless ok
ok, = run_go_step(structure, nested.merge("sub/go.mod" => MOD), chdir: "sub")
fail!("structure: a module in a directory must name the directory") if ok
ok, out = run_go_step(structure, nested.merge("sub/go.mod" => MOD.sub("Repo", "Repo/sub/v2")), chdir: "sub")
fail!("structure: the second major version of a module in a directory was rejected: #{out}") unless ok
upper = nested.reject { |path, _| path.start_with?("sub/") }.merge("Sub/go.mod" => MOD.sub("Owner/Repo", "owner/repo/Sub"), "Sub/lib.go" => LIB, "Sub/lib_test.go" => LIB_TEST)
ok, out = run_go_step(structure, upper, chdir: "Sub")
fail!("structure: a module in a directory of a lower-case path was rejected: #{out}") unless ok
ok, = run_go_step(structure, upper.merge("Sub/go.mod" => MOD.sub("Owner/Repo", "owner/repo/sub")), chdir: "Sub")
fail!("structure: a module path must keep the case of its directory") if ok
# Backlog is reported and fails nothing.
ok, out = run_go_step(structure, GOOD.merge("tool/main.go" => "package main\n\nfunc main() {}\n", "cmd/x/main.go" => "// Command x.\npackage main\n\nfunc main() {}\n",
                                            "bare/bare.go" => "package bare\n\n// B is a value.\nconst B = 1\n"))
fail!("structure: backlog must not fail: #{out}") unless ok
fail!("structure: a stray package main must be reported: #{out}") unless out.include?("package main outside cmd/<name>/ and the module root: tool/main.go")
fail!("structure: cmd/<name>/ is where a command lives: #{out}") if out.include?("cmd/x/main.go")
fail!("structure: a package without tests must be reported: #{out}") unless out.include?("packages without tests: github.com/Owner/Repo/bare")

# go generate: a module without a directive passes, a current artefact passes, a stale one fails and is named.
generate = step.call("test", "go generate changes nothing")["run"]
GEN = { "go.mod" => MOD, "lib.go" => "package lib\n\n//go:generate go run ./cmd/gen\n", "word.txt" => "one\n",
        "cmd/gen/main.go" => "package main\n\nimport \"os\"\n\nfunc main() {\n\ttext, _ := os.ReadFile(\"word.txt\")\n\t_ = os.WriteFile(\"word_gen.txt\", text, 0o644)\n}\n" }.freeze
ok, out = run_go_step(generate, GOOD)
fail!("generate: a module without a directive: #{out}") unless ok && out.include?("no go:generate directive")
ok, out = run_go_step(generate, GEN.merge("word_gen.txt" => "one\n"))
fail!("generate: a current artefact was rejected: #{out}") unless ok
ok, out = run_go_step(generate, GEN.merge("word_gen.txt" => "stale\n"))
fail!("generate: a stale artefact was accepted") if ok
fail!("generate: the stale file must be named: #{out}") unless out.include?("::error::go generate changed files") && out.include?("word_gen.txt")
ok, out = run_go_step(generate, GEN)
fail!("generate: an artefact that was never committed was accepted") if ok || !out.include?("word_gen.txt")
# A checkout on Windows ends its lines in CRLF, and the generator writes LF: the same content to git, in another size.
windows = { "core.autocrlf" => "true" }
ok, out = run_go_step(generate, GEN.merge("word_gen.txt" => "one\r\n"), config: windows)
fail!("generate: a current artefact was rejected for its line endings: #{out}") unless ok
ok, out = run_go_step(generate, GEN.merge("word_gen.txt" => "stale\r\n"), config: windows)
fail!("generate: a stale artefact was accepted beside other line endings") if ok || !out.include?("word_gen.txt")

go_release = load_workflow(".github/workflows/reusable-release-go.yml")
release_steps = go_release.dig("jobs", "release", "steps")
ancestry = release_steps.index { |step| step["name"] == "Require the release tag on origin/main" }
install = release_steps.index { |step| step["name"] == "Install goreleaser" }
build = release_steps.index { |step| step["name"] == "Build and upload" }
config = release_steps.index { |step| step["name"] == "Validate GoReleaser checksum configuration" }
verify = release_steps.index { |step| step["name"] == "Verify configured GoReleaser checksums" }
attest = release_steps.index { |step| step["name"] == "Attest build provenance" }

fail!("reusable-release-go.yml: tag ancestry must be checked before GoReleaser") unless ancestry && install && build && ancestry < install && ancestry < build
fail!("reusable-release-go.yml: goreleaser installation must allow automatic Go toolchains") unless release_steps[install].dig("env", "GOTOOLCHAIN") == "auto"
fail!("reusable-release-go.yml: release commands must use the installed Go toolchain") unless go_release.dig("env", "GOTOOLCHAIN") == "local"
fail!("reusable-release-go.yml: checksum configuration must be validated before publishing") unless config && build && config < build
fail!("reusable-release-go.yml: checksum configuration must fix the attested filename and algorithm") unless release_steps[config].dig("run").include?(".checksum.name_template // \"\"") &&
  release_steps[config].dig("run").include?(".checksum.algorithm // \"sha256\"") &&
  release_steps[config].dig("run").include?(".checksum.disable // false") &&
  release_steps[config].dig("run").include?(".checksum.split // false") &&
  release_steps[config].dig("run").include?("checksums.txt") && release_steps[config].dig("run").include?("sha256")
fail!("reusable-release-go.yml: checksums must be verified before attestation") unless verify && attest && verify < attest
fail!("reusable-release-go.yml: checksum verification must validate every checksum") unless release_steps[verify].dig("run").include?("sha256sum --check --strict checksums.txt")

puts "go workflow: ok"
