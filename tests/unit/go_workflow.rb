# Go in the stages: what Build, Unit, Vuln and the fuzzing do with a module, the linting of reusable-go.yml, and the safeguards
# of a Go release.
require "digest"
require "fileutils"
require "json"
require "open3"
require "tmpdir"
require "yaml"

ROOT = File.expand_path("../..", __dir__)

def load_workflow(path)
  YAML.safe_load_file(File.join(ROOT, path))
end

def fail!(message) = raise(message)

# reusable-go.yml lints, and then calls the stages for Go alone, with what its own caller has given.
older = load_workflow(".github/workflows/reusable-go.yml")
GATES = %w[build unit vuln].to_h { |stage| [stage, load_workflow(".github/workflows/reusable-gate-#{stage}.yml")] }.freeze
fuzzing = load_workflow(".github/workflows/reusable-fuzz.yml")
handed = { "build" => { "go-platforms" => "platforms", "go-tags" => "tags", "go-cross" => "cross" }, "unit" => { "go-platforms" => "platforms", "go-tags" => "tags" }, "vuln" => {} }
handed.each do |stage, names|
  called = older.dig("jobs", stage)
  fail!("reusable-go.yml: #{stage}: #{called}") unless called.slice("name", "uses", "permissions", "with") ==
    { "name" => stage.capitalize, "uses" => "./.github/workflows/reusable-gate-#{stage}.yml", "permissions" => { "contents" => "read" },
      "with" => { "technology" => "Go" }.merge(names.transform_values { |name| "${{ inputs.#{name} }}" }) }
end
fail!("reusable-go.yml: a caller switches off this one, and fuzzing is called beside it, because it logs issues") unless
  older["jobs"]["vuln"]["if"] == "inputs.vuln" && older["jobs"].keys == %w[modules lint build unit vuln]
jobs = older.fetch("jobs").slice("modules", "lint").merge(GATES.transform_values { |gate| gate["jobs"].values.last }, fuzzing["jobs"].slice("fuzz", "issues"))
step = ->(job, name) { jobs.dig(job, "steps").find { |item| item["name"].to_s.start_with?(name) } || fail!("#{job}: missing step #{name}") }

# Native: Go's own toolchain does it; callers need no Makefile or go.work.
text = %w[reusable-go.yml reusable-fuzz.yml].map { |file| File.read(File.join(ROOT, ".github/workflows", file)) }.join
fail!("reusable-go.yml: the Go gate must not run make") if text.match?(/^\s*(run: |)make\b/) || text.include?("make conform")
fail!("reusable-go.yml: the Go gate must not require go.work") if text.include?("hashFiles('go.work')")

ON_GO = /\A\s*(?:if |GOTOOLCHAIN=\S+ )?(?:go|gofmt|govulncheck) /
%w[lint build unit vuln fuzz].each do |job|
  fail!("#{job} must use the installed Go toolchain") unless jobs.dig(job, "env", "GOTOOLCHAIN") == "local"
  fail!("#{job} must build each module on its own") unless jobs.dig(job, "env", "GOWORK") == "off"
  folder = job == "lint" ? "matrix.module" : "matrix.folder"
  whole = jobs.dig(job, "defaults", "run", "working-directory")
  steps = jobs.dig(job, "steps").select { |item| item["run"].to_s.lines.any? { |line| line.match?(ON_GO) } } - [jobs.dig(job, "steps").find { |item| item["name"] == "Install govulncheck" }]
  elsewhere = steps.reject { |item| (item["working-directory"] || whole) == "${{ #{folder} }}" }.map { |item| item["name"] }
  fail!("#{job}: these run Go and not in the module's directory: #{elsewhere}") unless steps.any? && elsewhere.empty?
  setup = jobs.dig(job, "steps").find { |item| item["uses"].to_s.start_with?("actions/setup-go@") }
  fail!("#{job} must take Go from the module's go.mod") unless setup.dig("with", "go-version-file") == "${{ #{folder} }}/go.mod"
  fail!("#{job}: setup-go must not keep a second cache") unless setup.dig("with", "cache") == false
end

# A check starts from the modules and builds of an earlier run, told apart by all that decides what they are. Build fills one
# for the stages behind it, which only read it.
is_cache = ->(item) { item["uses"].to_s.start_with?("actions/cache") }
STAGED = ["go-${{ matrix.os }}", "matrix.folder"].freeze
{ "lint" => ["go-lint-${{ runner.os }}-${{ runner.arch }}", "matrix.module"], "build" => STAGED, "unit" => STAGED, "vuln" => STAGED }.each do |job, (where, folder)|
  steps = jobs.dig(job, "steps")
  kept = step.call(job, "Take up the modules and builds")
  fail!("#{job} must take them up before it runs Go") unless steps.index(kept) < steps.index { |item| item["run"].to_s.match?(/\bgo\b/) }
  prefix = "#{where}-${{ #{folder} }}-${{ steps.go.outputs.go-version }}-"
  requirements = "${{ hashFiles(format('{0}/go.mod', #{folder}), format('{0}/go.sum', #{folder})) }}"
  fail!("#{job}: the cache must name runner, module, Go and requirements") unless
    kept.dig("with", "key") == prefix + requirements && kept.dig("with", "restore-keys").strip == prefix && steps.any? { |item| item["id"] == "go" }
  folders = kept.dig("with", "path").lines(chomp: true)
  fail!("#{job} must keep Go's modules and builds") unless (%w[~/go/pkg/mod ~/.cache/go-build] - folders).empty?
  fail!("#{job}: only lint and Build fill a cache") unless kept["uses"].start_with?("actions/cache/restore@") == !%w[lint build].include?(job)
end
# The proof that somebody else can fetch and build the module starts from nothing, and so does what is released.
fail!("a module as a release must start from nothing") unless jobs.dig("build", "steps").select(&is_cache).all? { |item| item["if"] == "matrix.how == 'checkout'" }
releases = Dir[File.join(ROOT, ".github/workflows/reusable-release*.yml")]
fail!("only #{releases.size} release workflows were found") if releases.size < 4
releases.each do |file|
  YAML.safe_load_file(file)["jobs"].each do |job, body|
    Array(body["steps"]).each do |item|
      uses, cache = item["uses"].to_s, item.dig("with", "cache")
      warm = is_cache.call(item) || (uses.start_with?("actions/setup-go@") && cache != false) || (uses.start_with?("actions/setup-") && cache)
      fail!("#{File.basename(file)}: #{job}: what is released must not start from a cache: #{item['name']}") if warm
    end
  end
end
# A tool that has a release is taken from it and never compiled. What is left is govulncheck, which has none, and the
# two proofs that a module can be fetched and installed by anybody.
compiling = Dir[File.join(ROOT, ".github/workflows/*.yml")].sort.flat_map do |file|
  YAML.safe_load_file(file)["jobs"].values.flat_map { |job| Array(job["steps"]) }.select { |item| item["run"].to_s.match?(/^\s*(?:if |\()*(?:cd \S+ && )?(?:[A-Z]+=\S+ )*go (?:install|run) /) }.map { |item| item["name"] }
end
fail!("only a tool without a release is compiled: #{compiling}") unless
  compiling == ["Fetch the module and build it from outside", "Install govulncheck", "Fetch and install the release as anybody would"]
vulncheck = step.call("vuln", "Install govulncheck")
HELD = ".github/third_party/govulncheck".freeze
fail!("govulncheck must be built from the modules that BalrogsGate holds to their checksums, on a Go toolchain of its own choice") unless
  vulncheck["run"].include?("go install golang.org/x/vuln/cmd/govulncheck;") && vulncheck.dig("env", "GOTOOLCHAIN") == "auto" && vulncheck["working-directory"] == "build/gate/#{HELD}" &&
  step.call("vuln", "Checkout what govulncheck is made of")["with"] == { "repository" => "${{ job.workflow_repository }}", "ref" => "${{ job.workflow_sha }}", "path" => "build/gate", "persist-credentials" => false, "sparse-checkout" => HELD } &&
  File.read(File.join(ROOT, HELD, "go.mod")).match?(%r{^require golang\.org/x/vuln v\d+\.\d+\.\d+$}) && File.read(File.join(ROOT, HELD, "go.sum")).lines.size > 10
pin, linter_install = step.call("lint", "Find the golangci-lint pin"), step.call("lint", "Install golangci-lint")
fail!("reusable-go.yml: golangci-lint must come from the caller pre-commit pin") unless
  pin["run"].include?('select(.repo == "https://github.com/golangci/golangci-lint")') && linter_install.dig("env", "REV") == "${{ steps.#{pin['id']}.outputs.rev }}"
{ "gofmt" => "gofmt -l", "go vet" => 'go vet "${flags[@]}" ./...', "go mod tidy" => "go mod tidy -diff",
  "golangci-lint" => 'golangci-lint run "${config[@]}" ./...' }.each do |name, command|
  fail!("reusable-go.yml: lint must run #{command}") unless step.call("lint", name)["run"].include?(command)
end
fail!("reusable-go.yml: golangci-lint must verify its config") unless step.call("lint", "golangci-lint")["run"].include?('golangci-lint config verify "${config[@]}"')
fail!("Unit: tests must be uncached and shuffled") unless step.call("unit", "Test the module")["run"] == "go test -count=1 -shuffle=on -cover ./..."
fail!("Build: every module is built where it is tested") unless step.call("build", "Build the module").slice("if", "run") == { "if" => "matrix.how == 'checkout'", "run" => "go build ./..." }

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
inputs = (older["on"] || older[true]).dig("workflow_call", "inputs")
{ "vet-flags" => "string", "tags" => "string", "cross" => "string", "get-accessors" => "boolean" }.each do |name, type|
  fail!("reusable-go.yml: input #{name} must be a #{type} that is off by default") unless
    inputs.dig(name, "type") == type && [false, ""].include?(inputs.dig(name, "default"))
end
[*jobs.values, *GATES.values.map { |gate| gate.dig("jobs", "find") }, fuzzing.dig("jobs", "find")].each do |job|
  job.fetch("steps").each { |item| fail!("#{item['name']}: an input must reach a script through env") if item["run"].to_s.include?("${{") }
end
{ "build" => ["Build it with each build-tag set", "matrix.how == 'checkout' && inputs.go-tags != ''", 'CGO_ENABLED=0 go build -tags "$tags" ./...'],
  "unit" => ["Test it with each build-tag set", "matrix.technology == 'Go' && inputs.go-tags != ''", 'CGO_ENABLED=0 go test -count=1 -shuffle=on -cover -tags "$tags" ./...'] }.each do |job, (name, condition, command)|
  tagged = step.call(job, name)
  fail!("#{job}: each set of build tags, whenever the caller asked for it") unless tagged["if"] == condition && tagged["run"].include?(command) && tagged["env"] == { "TAGS" => "${{ inputs.go-tags }}" }
end
# Other platforms are built once, by the module as a release, and what go generate writes is held to its source once.
fail!("Build: go generate is held to its source once") unless step.call("build", "go generate changes nothing")["if"] == "matrix.first"

# Runs one step's script in a fresh repository holding the given files; returns [success, output].
def run_go_step(script, files, env: {}, chdir: ".", commit: true, config: {}, links: {})
  Dir.mktmpdir("go-step-") do |dir|
    files.each do |path, body|
      FileUtils.mkdir_p(File.join(dir, File.dirname(path)))
      File.write(File.join(dir, path), body)
    end
    links.each { |path, target| File.symlink(target, File.join(dir, path)) }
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
{ "reusable-go.yml" => step.call("modules", "The inputs are well-formed"),
  "Build" => GATES["build"].dig("jobs", "find", "steps").find { |item| item["name"] == "The inputs are well-formed" } }.each do |where, shape|
  well = ->(env) { run_go_step(shape["run"], {}, env: { "VET_FLAGS" => "", "TAGS" => "", "CROSS" => "" }.merge(env), commit: false) }
  fail!("#{where}: inputs: none given was rejected") unless well.call({}).first
  fail!("#{where}: inputs: well-formed ones were rejected") unless
    well.call("VET_FLAGS" => "-unsafeptr=false -copylocks", "TAGS" => "slow integration,fuse", "CROSS" => "windows/amd64 darwin/arm64").first
  { "CROSS" => ["windows", "windows/amd64;id", "Windows/amd64"], "TAGS" => ["slow;id", "a,,b", "$(id)"], "VET_FLAGS" => ["unsafeptr", "-x;id"] }.slice(*shape["env"].keys).each do |name, values|
    values.each do |value|
      ok, out = well.call(name => value)
      fail!("#{where}: inputs: #{name}=#{value.inspect} was accepted") if ok || !out.include?("::error::")
    end
  end
end

# golangci-lint: stand-ins for the download, for GitHub's record and for the installation. Without the record of the
# project's own workflow and of the pinned tag nothing is unpacked, and a record that cannot be read is asked for again.
{ 1 => [true, 1], 3 => [true, 3], 4 => [false, 3] }.each do |works_on, (good, tries)|
  Dir.mktmpdir("linter-") do |bin|
    { "curl" => "name=\"$(basename \"${@: -1}\" .tar.gz)\"; mkdir \"$name\"; echo linter > \"$name/golangci-lint\"; tar czf \"$name.tar.gz\" \"$name\"; rm -r \"$name\"",
      "gh" => "echo \"$*\" >> #{bin}/asked; [ \"$(wc -l < #{bin}/asked)\" -ge #{works_on} ]",
      "sudo" => "[ -s \"$2\" ] && echo \"$*\" >> #{bin}/installed", "sleep" => "" }.each do |name, body|
      File.write(File.join(bin, name), "#!/usr/bin/env bash\n#{body}\n")
      File.chmod(0o755, File.join(bin, name))
    end
    ok, out = run_go_step(linter_install["run"], {}, env: { "PATH" => "#{bin}:#{ENV.fetch('PATH')}", "REV" => "v2.16.0" }, commit: false)
    asked = File.readlines(File.join(bin, "asked"), chomp: true)
    installed = File.exist?(File.join(bin, "installed")) ? File.read(File.join(bin, "installed")) : ""
    fail!("golangci-lint: a record on attempt #{works_on}: #{ok}, #{asked.size} tries: #{out}") unless ok == good && asked.size == tries
    fail!("golangci-lint: GitHub must be asked for this archive, this workflow and this tag: #{asked}") unless asked.uniq ==
      ["attestation verify golangci-lint-2.16.0-linux-amd64.tar.gz --repo golangci/golangci-lint --signer-workflow golangci/golangci-lint/.github/workflows/release.yml --source-ref refs/tags/v2.16.0"]
    fail!("golangci-lint: installed is what the record is about, and nothing without one: #{installed}") unless
      installed == (good ? "install golangci-lint-2.16.0-linux-amd64/golangci-lint /usr/local/bin/golangci-lint\n" : "")
    fail!("golangci-lint: a missing record has to be told: #{out}") unless good || out.include?("::error::")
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
  "a replace by another version" => [GOOD.merge("go.mod" => "#{MOD}\nreplace example.com/x => example.com/y v1.0.0\n"), "a replace or an exclude"],
  "an exclude" => [GOOD.merge("go.mod" => "#{MOD}\nexclude example.com/x v1.0.0\n"), "a replace or an exclude"],
  "an untagged commit of our own" => [GOOD.merge("go.mod" => "#{MOD}\nrequire github.com/Owner/Lib v0.3.1-0.20261226010203-0123456789ab\n"), "a commit of our own that is no release (github.com/Owner/Lib)"],
  "an untagged commit of our own in lower case" => [GOOD.merge("go.mod" => "#{MOD}\nrequire github.com/owner/lib/v2 v2.0.0-20261226010203-0123456789ab\n"), "a commit of our own that is no release (github.com/owner/lib/v2)"],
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
# Our own releases, and what others never tagged.
["github.com/Owner/Lib v0.3.1", "github.com/Owner/Lib v0.3.1-rc.1", "github.com/Other/lib v0.0.0-20261226010203-0123456789ab", "github.com/OwnerElse/lib v0.0.0-20261226010203-0123456789ab"].each do |requirement|
  ok, out = run_go_step(structure, { "go.mod" => "#{MOD}\nrequire #{requirement}\n" })
  fail!("structure: the requirement #{requirement} was rejected: #{out}") unless ok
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
generate = step.call("build", "go generate changes nothing")["run"]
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

# fuzz: every fuzz test of the module, and of no other one in its folders; what breaks one is named, shown and kept.
fuzz = step.call("fuzz", "Every fuzz test, for a while")
fail!("fuzzing must be longer on a schedule") unless fuzz["env"] == { "SECONDS_EACH" => "${{ github.event_name == 'schedule' && inputs.seconds-scheduled || inputs.seconds }}", "JOB" => "${{ strategy.job-index }}" }
fail!("reusable-fuzz.yml: half a minute for a change, and five on a schedule") unless
  (fuzzing["on"] || fuzzing[true]).dig("workflow_call", "inputs").transform_values { |input| input["default"] } == { "seconds" => 30, "seconds-scheduled" => 300 }
restore, save = ["Take up what earlier runs learned", "Keep what this run learned"].map { |name| step.call("fuzz", name).fetch("with") }
fail!("reusable-go.yml: a run must take up what an earlier one kept") unless restore.values_at("path", "key") == save.values_at("path", "key") && save["key"].start_with?(restore["restore-keys"].strip)
target = ->(name, body) { "package x\n\nimport \"testing\"\n\nfunc #{name}(f *testing.F) {\n\tf.Add([]byte(\"a\"))\n\tf.Fuzz(func(t *testing.T, data []byte) {\n\t\t#{body}\n\t})\n}\n" }
HOLDS = "_ = len(data)".freeze
BREAKS = "if len(data) > 1 {\n\t\t\tpanic(\"two\")\n\t\t}".freeze
MODULE = { "go.mod" => "module example.invalid/x\n\ngo 1.21\n", "x.go" => "package x\n" }.freeze
# What was found, as the job that logs it gets it. A run without a finding has none.
FOUND = []
run_fuzz = lambda do |files|
  Dir.mktmpdir("fuzz-") do |temp|
    result = run_go_step(fuzz["run"], MODULE.merge(files), env: { "TMPDIR" => temp, "RUNNER_TEMP" => temp, "GITHUB_OUTPUT" => File.join(temp, "output"), "JOB" => "0", "SECONDS_EACH" => "1", "GOWORK" => "off", "GOFLAGS" => "", "GOMAXPROCS" => "4" })
    fail!("fuzz: a file without the number of its job would be overwritten by another module's") if Dir[File.join(temp, "fuzz-findings/*")].any? { |file| !File.basename(file).start_with?("0-") }
    # One file goes on to the job that logs it, with all of it.
    FOUND.replace(File.exist?(File.join(temp, "fuzz-findings-0.json")) ? JSON.parse(File.read(File.join(temp, "fuzz-findings-0.json"))) : [])
    said = File.exist?(File.join(temp, "output")) && File.read(File.join(temp, "output")).include?("findings=true")
    fail!("fuzz: the output has to say whether there is something to log: #{result.last}") unless said == FOUND.any?
    result
  end
end
ok, out = run_fuzz.call({ "a_test.go" => target.call("FuzzOne", HOLDS), "deep/x.go" => "package x\n", "deep/b_test.go" => target.call("FuzzTwo", HOLDS) })
fail!("fuzz: tests that hold were refused: #{out}") unless ok && %w[FuzzOne FuzzTwo].all? { |name| out.match?(/\| `#{name}` \| `example.invalid\/x(\/deep)?` \| [1-9][0-9]* \| holds \|/) }
ok, out = run_fuzz.call({ "a_test.go" => target.call("FuzzOne", BREAKS), "deep/x.go" => "package x\n", "deep/b_test.go" => target.call("FuzzTwo", HOLDS) })
fail!("fuzz: a finding is logged and turns nothing red: #{out}") unless ok && FOUND.size == 1 && FOUND[0]["title"] == "Fuzzing: FuzzOne in example.invalid/x breaks"
["::warning title=Fuzzing::FuzzOne in example.invalid/x breaks", "| `FuzzOne` | `example.invalid/x` |", "| **broken** |", "| `FuzzTwo` | `example.invalid/x/deep` |"].each { |text_| fail!("fuzz: the finding lacks #{text_}: #{out}") unless out.include?(text_) }

# Each kind of failure is told with its place, the fix it asks for, and an input that repeats it.
KINDS = { "FuzzIndex" => ["_ = Index(data)", "func Index(b []byte) byte {\n\tif len(b) > 1 {\n\t\treturn b[len(b)+int(b[0])]\n\t}\n\treturn 0\n}", "example.invalid/x.Index", "used as an index", "index out of range"],
          "FuzzMissing" => ["(&T{}).Set(data)", "type T struct{ m map[string]int }\n\nfunc (t *T) Set(b []byte) {\n\tif len(b) > 1 {\n\t\tt.m[string(b)] = 1\n\t}\n}", "example.invalid/x.(*T).Set", "Something is missing", "nil map"],
          "FuzzDeep" => ["_ = Deep(data)", "import \"runtime/debug\"\n\n// A small stack is full at once.\nfunc init() { debug.SetMaxStack(1 << 20) }\n\nfunc Deep(b []byte) int {\n\tif len(b) > 1 {\n\t\treturn Deep(b) + 1\n\t}\n\treturn 0\n}", "example.invalid/x.Deep", "Limit the depth", "fatal error: stack overflow"],
          "FuzzClaim" => ["if len(data) > 1 {\n\t\t\tt.Errorf(\"two are too many\")\n\t\t}", "", "a_test.go:9", "Decide whether the code or the claim is wrong", "two are too many"] }.freeze
KINDS.each do |name, (body, code, place, advice, reason)|
  ok, out = run_fuzz.call({ "a_test.go" => target.call(name, body), "y.go" => "package x\n\n#{code}\n" })
  text_ = FOUND.dig(0, "body").to_s
  fail!("fuzz: #{name}: #{FOUND}: #{out}") unless ok && FOUND.size == 1 && FOUND[0]["place"] == place
  recommended = text_[/## Recommended fix\n(.*?)## What happened/m, 1].to_s
  fail!("fuzz: #{name}: the recommended fix: #{text_}") unless recommended.include?(advice) && recommended.include?("Look at `#{place}")
  fail!("fuzz: #{name}: what happened is missing: #{text_}") unless text_[/## What happened\n(.*?)## The input/m, 1].to_s.include?(reason)
  repeat = text_[/run `go test -run='\^#{name}\$\/\^([0-9a-f]+)\$' example\.invalid\/x`/, 1]
  fail!("fuzz: #{name}: the input is missing: #{text_}") unless repeat && text_.include?("testdata/fuzz/#{name}/#{repeat}") && text_.include?("    go test fuzz v1\n    []byte(")
  # Only what the run printed can hold anything, and it stands indented: no line of it is Markdown.
  fail!("fuzz: #{name}: a line of the output is not indented: #{text_}") if text_[/## What happened\n(.*?)## The input/m, 1].lines.any? { |line| !line.start_with?("    ") && line != "\n" }
end
# A seed that breaks has no file of its own, and an input that runs without end is no finding for Go.
ok, out = run_fuzz.call({ "a_test.go" => target.call("FuzzSeed", "if len(data) == 1 {\n\t\t\tt.Errorf(\"one is too few\")\n\t\t}") })
fail!("fuzz: a seed that breaks: #{FOUND}: #{out}") unless ok && FOUND.dig(0, "body").to_s.include?("run `go test -run='^FuzzSeed$/^seed#0$' example.invalid/x`")
ok, out = run_fuzz.call({ "a_test.go" => target.call("FuzzLoop", "for len(data) > 0 {\n\t\t}") })
fail!("fuzz: a test that hardly ran has to be told: #{out}") unless ok && FOUND.empty? && out.include?("One of them may run without end") && out.include?("| hardly tried |")

# The job that logs it runs nothing of the caller's, and it alone may write, and nothing but issues.
issues = jobs.fetch("issues")
fail!("reusable-fuzz.yml: the job that logs writes issues, has no checkout, and runs only for a finding") if
  issues["permissions"] != { "issues" => "write" } || issues["steps"].any? { |item| item["uses"].to_s.include?("checkout") } || issues["if"] != "${{ !cancelled() && needs.fuzz.outputs.findings == 'true' }}"
logs = issues["steps"].last
# Two modules write into one folder, so each file carries the number of its job, and where the folder is does not hang on how many there are.
fail!("reusable-go.yml: what several jobs found has to end up in one folder") unless issues["steps"].first["with"] == { "pattern" => "fuzz-findings-*", "path" => "findings", "merge-multiple" => true } && logs["run"].include?("jq -c '.[]' findings/*.json")
# `known` maps the number of an open issue to its title and its text; `can` says what the token may do.
log_issues = lambda do |findings, known: {}, can: true, pull: "7"|
  Dir.mktmpdir("fuzz-issues-") do |dir|
    bin = File.join(dir, "bin")
    FileUtils.mkdir_p([bin, File.join(dir, "findings")])
    # Each from another module, and one module that has found two.
    findings.each_slice(2).with_index { |some, index| File.write(File.join(dir, "findings", "fuzz-findings-#{index}.json"), JSON.pretty_generate(some)) }
    File.write(File.join(dir, "open.json"), JSON.generate(known.map { |number, (title, _)| { "number" => number, "title" => title } }))
    known.each { |number, (_, text_)| File.write(File.join(dir, "issue-#{number}"), text_) }
    File.write(File.join(bin, "gh"), <<~SH, perm: 0o755)
      #!/usr/bin/env bash
      case "$1 $2" in
        "issue list") cat #{dir}/open.json ;;
        "issue view") cat "#{dir}/issue-$3" ;;
        "issue create" | "issue comment") #{can ? '' : 'echo "HTTP 403: Resource not accessible by integration" >&2; exit 1'}
          echo "$*" >> #{dir}/calls; cp body.md "#{dir}/body-$(wc -l < #{dir}/calls)"; echo "https://github.com/Owner/Repo/issues/9" ;;
      esac
    SH
    env = { "PATH" => "#{bin}:#{ENV.fetch('PATH')}", "GITHUB_STEP_SUMMARY" => File::NULL, "GH_REPO" => "Owner/Repo", "LABEL" => "fuzzing", "RUN" => "https://github.com/Owner/Repo/actions/runs/1", "PULL" => pull, "REF" => "main" }
    out, status = Open3.capture2e(env, "bash", "--noprofile", "--norc", "-e", "-o", "pipefail", "-c", logs["run"], chdir: dir)
    calls = File.exist?(File.join(dir, "calls")) ? File.readlines(File.join(dir, "calls"), chomp: true) : []
    [status.success?, out, calls, (1..calls.size).map { |number| File.read(File.join(dir, "body-#{number}")) }]
  end
end
one = { "title" => "Fuzzing: FuzzOne in example.invalid/x breaks", "place" => "example.invalid/x.(*T).Set", "body" => "The text\n" }
mark = "<!-- fuzzing found: example.invalid/x.(*T).Set -->"
fail!("issues: the step must be told where the run comes from") unless logs["env"].values_at("PULL", "REF", "RUN") ==
  ["${{ github.event.pull_request.number }}", "${{ github.ref_name }}", "${{ github.server_url }}/${{ github.repository }}/actions/runs/${{ github.run_id }}"]
_, _, _, bodies = log_issues.call([one], pull: "")
fail!("issues: a run for no pull request names its branch: #{bodies}") unless bodies[0].include?("Found by [this run](https://github.com/Owner/Repo/actions/runs/1) for `main`.")
ok, out, calls, bodies = log_issues.call([one])
fail!("issues: a new finding: #{calls}: #{out}") unless ok && calls == ["issue create --title #{one['title']} --label fuzzing --body-file body.md"] && bodies[0].start_with?("The text\n") && bodies[0].include?(mark) &&
  bodies[0].include?("[this run](https://github.com/Owner/Repo/actions/runs/1) for pull request #7")
ok, out, calls, = log_issues.call([one], known: { 5 => [one["title"], "The text\n#{mark}\n"], 6 => ["Fuzzing: FuzzOther in example.invalid/x breaks", ""] })
fail!("issues: a finding that is known must add nothing: #{calls}: #{out}") unless ok && calls.empty? && out.include?("Known already: #5")
ok, out, calls, = log_issues.call([one], known: { 5 => [one["title"], "<!-- fuzzing found: example.invalid/x.Other -->"] })
fail!("issues: the same test at another place belongs to its issue: #{calls}: #{out}") unless ok && calls == ["issue comment 5 --body-file body.md"]
ok, out, calls, = log_issues.call([one, one.merge("title" => "Fuzzing: FuzzTwo in example.invalid/x breaks")])
fail!("issues: each test gets an issue of its own: #{calls}: #{out}") unless ok && calls.size == 2
ok, out, calls, = log_issues.call([one], can: false)
fail!("issues: a token that may not write turns nothing red and is told: #{out}") unless ok && calls.empty? && out.include?("A pull request from a fork may not write one.")
hostile = one.merge("place" => "x --> <img src=x> `$(touch hacked)`")
ok, out, _, bodies = log_issues.call([hostile])
fail!("issues: a place is a name and nothing else: #{bodies}: #{out}") unless ok && bodies[0].lines.last == "<!-- fuzzing found: x--imgsrcx(touchhacked) -->\n"
ok, out = run_fuzz.call({ "a_test.go" => "package x\n\nimport \"testing\"\n\nfunc TestOne(t *testing.T) {}\n" })
fail!("fuzz: a module without a fuzz test is told so: #{out}") unless ok && out.include?("::warning title=Fuzzing::The module example.invalid/x has no fuzz test.")
ok, out = run_fuzz.call({ "a_test.go" => target.call("FuzzOne", "undefined()"), "deep/x.go" => "package x\n", "deep/b_test.go" => target.call("FuzzTwo", HOLDS) })
fail!("fuzz: tests that do not build are no missing tests, and the others still run: #{out}") if ok || !out.include?("::error title=Fuzzing::The tests of example.invalid/x do not build") || out.include?("has no fuzz test") || !out.include?("| `FuzzTwo` |")
{ "a Go that is too old" => { "go.mod" => "module example.invalid/x\n\ngo 9.99\n" }, "a go.mod that is none" => { "go.mod" => "nonsense\n" }, "a package that cannot be read" => { "x.go" => "packag x\n" } }.each do |case_, files|
  ok, out = run_fuzz.call({ "a_test.go" => target.call("FuzzOne", HOLDS) }.merge(files))
  fail!("fuzz: #{case_} must fail and never pass for a module without fuzz tests: #{out}") if ok || out.include?("has no fuzz test")
end
ok, out = run_fuzz.call({ "a_test.go" => target.call("FuzzOne", HOLDS), "other/go.mod" => "module example.invalid/y\n\ngo 1.21\n", "other/y.go" => "package y\n", "other/y_test.go" => target.call("FuzzOther", BREAKS).sub("package x", "package y") })
fail!("fuzz: another module in a folder has a job of its own: #{out}") unless ok && !out.include?("FuzzOther")

# fetch: the module as Go's proxy would make it, built from outside the checkout.
fail!("reusable-go.yml: a requirement must come from Go's proxy and from nowhere else") unless step.call("build", "Fetch the module").dig("env", "GOPROXY") == "https://proxy.golang.org"
outside = step.call("build", "Fetch the module and build it from outside")
fail!("a module as a release gets the tags and the platforms through env") unless outside["if"] == "matrix.how == 'release'" && outside["env"].except("GOPROXY") == { "TAGS" => "${{ inputs.go-tags }}", "CROSS" => "${{ inputs.go-cross }}" }
# Nothing of these modules is anywhere but in the test: a request that left would meet a dead end and fail the case.
# And no case waits for the next try.
AT_ONCE = Dir.mktmpdir("at-once-").tap { |dir| File.write(File.join(dir, "sleep"), "#!/bin/sh\n", perm: 0o755) }
at_exit { FileUtils.rm_rf(AT_ONCE) }
CLOSED = { "PATH" => "#{AT_ONCE}:#{ENV.fetch('PATH')}", "GOFLAGS" => "-modcacherw", "GOPROXY" => "off", "GOSUMDB" => "off", "TAGS" => "", "CROSS" => "",
           "HTTP_PROXY" => "http://127.0.0.1:9", "HTTPS_PROXY" => "http://127.0.0.1:9" }.freeze
fetch = lambda do |files, env: {}, **more|
  Dir.mktmpdir("fetch-") { |temp| run_go_step(outside["run"], files, env: CLOSED.merge("TMPDIR" => temp).merge(env), **more) }
end
hello = ->(path) { "// Command hello greets.\npackage main\n\nimport (\n\t\"fmt\"\n\n\tlib \"#{path}\"\n)\n\nfunc main() { fmt.Println(lib.Name()) }\n" }
SOUND = GOOD.merge("cmd/hello/main.go" => hello.call("github.com/Owner/Repo"), "internal/web/web.go" => "package web\n\nimport _ \"embed\"\n\n//go:embed page.html\nvar Page string\n", "internal/web/page.html" => "<p>\n",
                   # Go heeds no export-ignore, and neither may the proof.
                   ".gitattributes" => "page.html export-ignore\n").freeze
ok, out = fetch.call(SOUND)
fail!("fetch: a sound module was rejected: #{out}") unless ok && out.include?("github.com/Owner/Repo: fetched as a release would be, and built from outside. Commands installed: github.com/Owner/Repo/cmd/hello")
ok, out = fetch.call(GOOD, env: { "TAGS" => "slow integration,fuse", "CROSS" => "windows/amd64" })
fail!("fetch: every build-tag set and platform must be built: #{out}") unless ok && ["build tags slow\n", "build tags integration,fuse\n", "the same for windows/amd64\n", "Commands installed: none"].all? { |line| out.include?(line) }
{ "owner/repo" => ".", "Owner/Repo/v2" => ".", "Owner/Repo/sub" => "sub", "Owner/Repo/sub/v3" => "sub", "Owner/Repo/deep/sub" => "deep/sub" }.each do |path, folder|
  inside = SOUND.merge("go.mod" => MOD.sub("Owner/Repo", path), "cmd/hello/main.go" => hello.call("github.com/#{path}")).transform_keys { |name| folder == "." ? name : "#{folder}/#{name}" }
  ok, out = fetch.call(inside, chdir: folder)
  fail!("fetch: the module #{path} in #{folder} was rejected: #{out}") unless ok
end
page = ->(pattern) { "package web\n\nimport \"embed\"\n\n//go:embed #{pattern}\nvar Assets embed.FS\n" }
vendored = SOUND.merge("internal/web/assets/site.css" => "p {}\n", "internal/web/assets/vendor/lib/app.js" => "app()\n")
in_folder = { "sub/go.mod" => MOD.sub("Repo", "Repo/sub"), "sub/lib.go" => LIB, "shared/more.go" => "package lib\n\n// More is more.\nconst More = 1\n" }
{ "an embedded file under vendor" => [vendored.merge("internal/web/web.go" => page.call("assets/vendor/lib/app.js")), {}, "pattern assets/vendor/lib/app.js: no matching files found"],
  "an embedded folder with vendor in it" => [vendored.merge("internal/web/web.go" => page.call("assets")), {}, "github.com/Owner/Repo/internal/web/assets/vendor/lib/app.js\n"],
  "a file name Go refuses" => [SOUND.merge("testdata/what?.txt" => "x\n"), {}, "malformed file path"],
  "names that differ in case alone" => [SOUND.merge("docs/Notes.md" => "a\n", "docs/notes.md" => "b\n"), {}, "case-insensitive file name collision"],
  "a requirement nobody serves" => [SOUND.merge("go.mod" => "#{MOD}\nrequire example.com/nowhere v1.0.0\n"), {}, "Go's proxy does not serve a version that go.mod names"],
  "a source file that is a link" => [in_folder, { links: { "sub/more.go" => "../shared/more.go" }, chdir: "sub" }, "github.com/Owner/Repo/sub/more.go\n"] }.each do |name, (files, more, message)|
  ok, out = fetch.call(files, **more)
  fail!("fetch: #{name} was accepted") if ok
  fail!("fetch: #{name} must be named: #{out}") unless out.include?("::error title=Go module::") && out.include?(message)
end

# A release of a Go module is two jobs: one builds, with the repository's own hooks in it, and may only read. The other builds
# nothing, runs nothing of the repository's, and has none of its files but the archives.
archives = load_workflow(".github/workflows/reusable-go-archives.yml")
go_release = load_workflow(".github/workflows/reusable-release-go.yml")
build_steps = archives.dig("jobs", "archives", "steps")
publish_steps = go_release.dig("jobs", "publish", "steps")
place = ->(steps, name) { steps.index { |item| item["name"] == name } || fail!("release go: no step #{name}") }
ancestry, install, config, build, verify, keep = ["Require the release tag on origin/main", "Install goreleaser (checksum pinned)", "Validate GoReleaser checksum configuration",
  "Build the archives", "Verify configured GoReleaser checksums", "Keep the archives for the job that publishes"].map { |name| place.call(build_steps, name) }
fail!("reusable-go-archives.yml: the tag, the tool and the configuration are checked before anything is built, and what was built before it is kept") unless
  ancestry < install && install < config && config < build && build < verify && verify < keep && keep == build_steps.size - 1
fail!("reusable-go-archives.yml: goreleaser comes from its release and is checked before it is unpacked") unless
  build_steps[install]["run"].match?(%r{goreleaser/releases/download/v\$GORELEASER_VERSION/.*\$GORELEASER_SHA256 .*sha256sum -c -.*tar xzf}m) && archives.dig("env", "GORELEASER_SHA256").to_s.match?(/\A[0-9a-f]{64}\z/)
fail!("reusable-go-archives.yml: release commands must use the installed Go toolchain") unless archives.dig("env", "GOTOOLCHAIN") == "local"
fail!("reusable-go-archives.yml: checksum configuration must fix the attested filename and algorithm") unless
  ['.checksum.name_template // ""', '.checksum.algorithm // "sha256"', ".checksum.disable // false", ".checksum.split // false", "checksums.txt", "sha256"].all? { |part| build_steps[config]["run"].include?(part) }
fail!("reusable-go-archives.yml: it may read, and holds no token") unless archives.dig("jobs", "archives", "permissions") == { "contents" => "read" } && !archives.to_s.match?(/github\.token|secrets\./)
only = build_steps.select { |item| item.key?("if") }.to_h { |item| [item["name"], item["if"]] }
fail!("reusable-go-archives.yml: only a release is held to its tag: #{only}") unless only == { "Require the release tag on origin/main" => "inputs.release" }
asks = ->(flow) { (flow["on"] || flow[true]).dig("workflow_call", "inputs").transform_values { |input| input["default"] } }
fail!("release go: the module at the root unless told otherwise") unless asks.call(archives) == { "directory" => ".", "release" => false } && asks.call(go_release) == { "directory" => "." }

fail!("reusable-release-go.yml: it takes the archives of a release from the job that may only read") unless go_release["jobs"].keys == %w[archives publish] && go_release.dig("jobs", "archives") ==
  { "name" => "Archives", "uses" => "./.github/workflows/reusable-go-archives.yml", "permissions" => { "contents" => "read" }, "with" => { "directory" => "${{ inputs.directory }}", "release" => true } }
THREE = { "contents" => "write", "id-token" => "write", "attestations" => "write" }.freeze
fail!("reusable-release-go.yml: publishing needs three permissions, and so does its caller") unless go_release.dig("jobs", "publish", "permissions") == THREE &&
  load_workflow("templates/release-go.yml").dig("jobs", "release", "permissions") == THREE
# Nothing is uploaded that was not attested, and nothing is attested that is not what was built.
fail!("reusable-release-go.yml: take, check, attest, upload, and nothing else: #{publish_steps.map { |item| item['name'] }}") unless
  publish_steps.map { |item| [item["name"], item["uses"]&.split("@")&.first] } == [["Take the archives", "actions/download-artifact"], ["Hold them to their checksums once more", nil],
    ["Attest build provenance", "actions/attest-build-provenance"], ["Upload what was attested", nil]] && publish_steps.none? { |item| item.key?("if") }
fail!("reusable-release-go.yml: what is taken, checked, attested and uploaded has to be the same") unless
  build_steps[keep]["with"].slice("name", "path") == { "name" => "${{ steps.verify.outputs.artifact }}", "path" => "${{ runner.temp }}/${{ steps.verify.outputs.artifact }}" } && build_steps[verify]["id"] == "verify" &&
  archives.dig("jobs", "archives", "outputs") == { "artifact" => "${{ steps.verify.outputs.artifact }}" } && (archives["on"] || archives[true]).dig("workflow_call", "outputs", "artifact", "value") == "${{ jobs.archives.outputs.artifact }}" &&
  publish_steps[0]["with"] == { "name" => "${{ needs.archives.outputs.artifact }}", "path" => "${{ runner.temp }}" } && publish_steps[1]["env"] == { "ARTIFACT" => "${{ needs.archives.outputs.artifact }}" } &&
  publish_steps[3]["working-directory"] == "archives" && publish_steps[2]["with"] == { "subject-checksums" => "archives/checksums.txt" }
fail!("reusable-release-go.yml: only the upload may hold the token") unless publish_steps.select { |item| item.to_s.include?("github.token") }.map { |item| item["name"] } == ["Upload what was attested"]
# What goreleaser and gh are told, by stand-ins that say it: no build publishes, and what checksums.txt names is uploaded, no more.
told = lambda do |body, tool, files, env|
  Dir.mktmpdir("release-go-") do |bin|
    File.write(File.join(bin, tool), "#!/usr/bin/env bash\nprintf '%s|' \"$@\"\n")
    File.chmod(0o755, File.join(bin, tool))
    run_go_step(body, files, env: { "PATH" => "#{bin}:#{ENV.fetch('PATH')}" }.merge(env), commit: false)
  end
end
{ "true" => "release|--clean|--skip=publish|", "false" => "release|--clean|--snapshot|" }.each do |release, words|
  ok, out = told.call(build_steps[build]["run"], "goreleaser", {}, { "RELEASE" => release })
  fail!("release go: with release #{release}: #{out}") unless ok && out == words
end
# Only what checksums.txt names goes on to the job that publishes, and nothing does that is not what goreleaser has written down.
built = { "greet_1.2.0_linux_amd64.tar.gz" => "an archive\n", "greet 1.2.0 windows.zip" => "another\n" }
sums_of = ->(files) { files.map { |name, body| "#{Digest::SHA256.hexdigest(body)}  #{name}\n" }.join }
KEPT = []
HANDED = File.join(Dir.mktmpdir("handed-"), "go-archives.tar").freeze
at_exit { FileUtils.rm_rf(File.dirname(HANDED)) }
hand_on = lambda do |files, directory = "."|
  Dir.mktmpdir("archives-") do |temp|
    said = File.join(temp, "said")
    ok, out = run_go_step(build_steps[verify]["run"], files.transform_keys { |name| "dist/#{name}" }, env: { "RUNNER_TEMP" => temp, "GITHUB_OUTPUT" => said, "DIRECTORY" => directory }, commit: false)
    KEPT << (File.exist?(said) ? File.read(said) : nil)
    tar = Dir[File.join(temp, "*.tar")].first
    FileUtils.cp(tar, HANDED) if tar
    [ok, out, tar ? Open3.capture2("tar", "-tf", tar).first.lines(chomp: true).sort : []]
  end
end
ok, out, taken = hand_on.call(built.merge("checksums.txt" => sums_of.call(built), "metadata.json" => "{}"))
fail!("release go: what is handed on: #{taken}: #{out}") unless ok && taken == [*built.keys, "checksums.txt"].sort
# Two modules that are released in one run may not take each other's archives.
%w[tools/x tools-x .].each { |directory| hand_on.call(built.merge("checksums.txt" => sums_of.call(built)), directory) }
fail!("release go: the archives of each module need a name of their own: #{KEPT}") unless KEPT.all?(/\Aartifact=go-archives-\h{12}\.tar\n\z/) && KEPT.first == KEPT.last && KEPT.uniq.size == 3
{ "another file than was written down" => built.merge("greet 1.2.0 windows.zip" => "changed\n", "checksums.txt" => sums_of.call(built)), "no manifest" => built,
  "a file that is gone" => built.first(1).to_h.merge("checksums.txt" => sums_of.call(built)) }.each do |what, files|
  ok, out, taken = hand_on.call(files)
  fail!("release go: #{what} was handed on: #{taken}: #{out}") if ok || !taken.empty?
end
# The job that publishes unpacks them, and takes nothing that is no file or not as it was built.
hand_on.call(built.merge("checksums.txt" => sums_of.call(built)))
take_up = lambda do |change = nil|
  Dir.mktmpdir("taken-") do |temp|
    FileUtils.cp(HANDED, temp)
    if change
      Dir.mktmpdir("changed-") do |other|
        system("tar", "-xf", HANDED, chdir: other, exception: true)
        change.call(other)
        system("tar", "-cf", File.join(temp, "go-archives.tar"), *Dir.children(other), chdir: other, exception: true)
      end
    end
    run_go_step(publish_steps[1]["run"], {}, env: { "RUNNER_TEMP" => temp, "ARTIFACT" => "go-archives.tar" }, commit: false)
  end
end
ok, out = take_up.call
fail!("release go: the archives as they were built are refused: #{out}") unless ok
ok, = take_up.call(->(folder) { File.write(File.join(folder, built.keys.last), "changed\n") })
fail!("release go: an archive that was changed on the way would be attested") if ok
ok, out = take_up.call(->(folder) { File.symlink("/etc/hostname", File.join(folder, "link")) })
fail!("release go: a link would be taken for a file: #{out}") if ok || !out.include?("nothing else")
sums = "#{'a' * 64}  greet_1.2.0_linux_amd64.tar.gz\n#{'b' * 64} *greet 1.2.0 windows.zip\n"
ok, out = told.call(publish_steps[3]["run"], "gh", { "checksums.txt" => sums, "metadata.json" => "{}" }, { "GITHUB_REF_NAME" => "v1.2.0" })
fail!("release go: the upload has to take what checksums.txt names, and the file itself: #{out}") unless
  ok && out == "release|upload|v1.2.0|--repo|Owner/Repo|greet_1.2.0_linux_amd64.tar.gz|greet 1.2.0 windows.zip|checksums.txt|"

puts "go workflow: ok"
