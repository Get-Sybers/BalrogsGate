# Go workflow toolchain, workspace, release ancestry and attestation safeguards.
require "yaml"

ROOT = File.expand_path("..", __dir__)

def load_workflow(path)
  YAML.safe_load_file(File.join(ROOT, path))
end

def fail!(message) = raise(message)

go_workflow = load_workflow(".github/workflows/reusable-go.yml")
conform = go_workflow.dig("jobs", "conform")
install_linter = conform.fetch("steps").find { |step| step["name"].to_s.start_with?("Install golangci-lint") }
fail!("reusable-go.yml: tool installation must allow automatic Go toolchains") unless install_linter.dig("env", "GOTOOLCHAIN") == "auto"

%w[conform standalone vuln].each do |job|
  fail!("reusable-go.yml: #{job} must use the installed Go toolchain") unless go_workflow.dig("jobs", job, "env", "GOTOOLCHAIN") == "local"
  setup = go_workflow.dig("jobs", job, "steps").find { |step| step["uses"].to_s.start_with?("actions/setup-go@") }
  fail!("reusable-go.yml: #{job} must prefer go.work") unless
    setup.dig("with", "go-version-file") == "${{ hashFiles('go.work') != '' && 'go.work' || 'go.mod' }}"
end

standalone = go_workflow.dig("jobs", "standalone")
fail!("reusable-go.yml: standalone must not disable go.work") if standalone.dig("env", "GOWORK") == "off"
%w[Build Test].each do |name|
  step = standalone.fetch("steps").find { |item| item["name"] == name }
  fail!("reusable-go.yml: #{name} must enumerate workspace modules") unless step.dig("run").include?("go list -m -f '{{if .Main}}{{.Dir}}{{end}}'")
  fail!("reusable-go.yml: #{name} must run each member independently") unless step.dig("run").include?("GOWORK=off go ")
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
