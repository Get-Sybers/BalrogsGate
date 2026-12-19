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
{ "gofmt" => "gofmt -l", "go vet" => "go vet ./...", "go mod tidy" => "go mod tidy -diff",
  "golangci-lint" => 'golangci-lint run "${config[@]}" ./...' }.each do |name, command|
  fail!("reusable-go.yml: lint must run #{command}") unless step.call("lint", name)["run"].include?(command)
end
fail!("reusable-go.yml: golangci-lint must verify its config") unless step.call("lint", "golangci-lint")["run"].include?('golangci-lint config verify "${config[@]}"')
fail!("reusable-go.yml: tests must be uncached and shuffled") unless step.call("test", "Test")["run"] == "go test -count=1 -shuffle=on ./..."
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
