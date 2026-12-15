# Container workflow builds from the caller's Bake target, scans exact
# platform digests before promotion, and keeps registry write access off PRs.
require "yaml"
require "json"
require "open3"
require "tmpdir"

ROOT = File.expand_path("..", __dir__)
workflow = YAML.safe_load_file(File.join(ROOT, ".github/workflows/reusable-container.yml"))
template = YAML.safe_load_file(File.join(ROOT, "templates/ci-container.yml"))
inputs = workflow.fetch(true).dig("workflow_call", "inputs")
jobs = workflow.fetch("jobs")

def fail!(message) = raise(message)
def run(job, name)
  job.fetch("steps").find { |step| step["name"] == name }.fetch("run")
end

fail!("container template must require its Bake target") unless
  template.dig("jobs", "image", "with", "bake-target") == "REPLACE_WITH_BAKE_TARGET"
fail!("reusable container must require a Bake target") unless
  inputs.dig("bake-target", "type") == "string" && inputs.dig("bake-target", "required") == true

scan = jobs.fetch("scan")
fail!("candidate build must only run outside PRs and merge queues") unless
  scan["if"].include?("github.event_name != 'pull_request'") &&
  scan["if"].include?("github.event_name != 'merge_group'")
build = run(scan, "Build candidate with caller Bake target")
fail!("candidate build must use Bake, push once, and override platform/output") unless
  build.include?("docker buildx bake") &&
  build.include?("--push") &&
  build.include?("$BAKE_TARGET.platform=$platform") &&
  build.include?("$BAKE_TARGET.output=type=registry")
fail!("candidate must be the only pre-scan writer") unless scan.dig("permissions", "packages") == "write"
scan_steps = scan.fetch("steps")
checkout = scan_steps.find { |step| step["name"] == "Checkout" }
ancestry = scan_steps.index { |step| step["name"] == "Require tagged commit on the default branch" }
login = scan_steps.index { |step| step["name"] == "Log in to GHCR" }
fail!("tag ancestry must be checked before registry access and builds") unless
  checkout.dig("with", "fetch-depth") == 0 && ancestry && login && ancestry < login &&
  ancestry < scan_steps.index { |step| step["name"] == "Build candidate with caller Bake target" } &&
  scan_steps[ancestry]["if"].include?("refs/tags/")
Dir.mktmpdir("container-ancestry-") do |dir|
  git = ->(*args) { system("git", *args, chdir: dir, out: File::NULL, err: File::NULL) || raise("git #{args.join(' ')} failed") }
  git.call("init", "-q")
  git.call("config", "user.name", "CI fixture")
  git.call("config", "user.email", "ci-fixture@example.invalid")
  git.call("commit", "--allow-empty", "-qm", "base")
  git.call("update-ref", "refs/remotes/origin/default", "HEAD")
  check = -> { Open3.capture3({ "DEFAULT_BRANCH" => "default" }, "bash", "-e", "-c", scan_steps[ancestry].fetch("run"), chdir: dir).last.success? }
  fail!("reachable tagged commit rejected") unless check.call
  git.call("commit", "--allow-empty", "-qm", "unreviewed")
  fail!("unreachable tagged commit accepted") if check.call
end

pr_scan = jobs.fetch("pr-scan")
fail!("pull-request scan must not have registry write access") if pr_scan.dig("permissions", "packages") == "write"
fail!("pull-request scan must not log in to the registry") if
  pr_scan.fetch("steps").any? { |step| step["uses"].to_s.include?("docker/login-action") }
fail!("PR scan must use the Bake target with local-output overrides") unless
  run(pr_scan, "Build and load caller Bake target").include?("$BAKE_TARGET.output=type=docker")

candidate_scan = run(scan, "Vulnerability gate for each platform digest")
fail!("candidate scan must inspect and scan platform digests") unless
  candidate_scan.include?("imagetools inspect --raw") &&
  candidate_scan.include?("trivy image")
fail!("candidate scan must not depend on caller repository scripts") if
  candidate_scan.include?(".github/scripts/")
fail!("hadolint must use Bake context and Dockerfile defaults") unless
  run(jobs.fetch("hadolint"), "Lint the Bake target Dockerfile").include?('context // "."') &&
  run(jobs.fetch("hadolint"), "Lint the Bake target Dockerfile").include?('dockerfile // "Dockerfile"')

publish = jobs.fetch("publish")
fail!("publish must wait for candidate scans") unless Array(publish.fetch("needs")) == ["scan"]
fail!("metadata-action must disable automatic latest") unless
  publish.fetch("steps").find { |step| step["id"] == "meta" }.dig("with", "flavor") == "latest=false"
fail!("publish must promote and verify the scanned digest") unless
  run(publish, "Promote exact scanned digest to release tags").include?("imagetools create") &&
  run(publish, "Promote exact scanned digest to release tags").include?('!= "$DIGEST"')
fail!("publish must not rebuild") if publish.fetch("steps").any? { |step| step["uses"].to_s.include?("build-push-action") }

manifest = {
  "manifests" => [
    { "digest" => "sha256:amd64", "platform" => { "os" => "linux", "architecture" => "amd64" } },
    { "digest" => "sha256:arm64", "platform" => { "os" => "linux", "architecture" => "arm64", "variant" => "v8" } },
    { "digest" => "sha256:attestation", "platform" => { "os" => "unknown", "architecture" => "unknown" } }
  ]
}
stubbed_scan = <<~BASH + candidate_scan
  docker() { printf '%s' "$TEST_MANIFEST"; }
  trivy() { printf 'trivy'; printf ' %s' "$@"; printf '\\n'; }
BASH
env = {
  "PLATFORMS" => "linux/amd64,linux/arm64",
  "IMAGE" => "ghcr.io/test/image",
  "DIGEST" => "sha256:index",
  "TEST_MANIFEST" => JSON.generate(manifest)
}
output, error, status = Open3.capture3(
  env, "bash", "-eo", "pipefail", "-c", stubbed_scan, chdir: "/"
)
fail!("inline scan rejected requested platform digests: #{error}") unless status.success?
trivy_calls = output.lines.grep(/^trivy /)
fail!("inline scan did not scan each platform digest") unless
  trivy_calls.length == 2 &&
  trivy_calls.any? { |line| line.include?("ghcr.io/test/image@sha256:amd64") } &&
  trivy_calls.any? { |line| line.include?("ghcr.io/test/image@sha256:arm64") }

manifest["manifests"] << {
  "digest" => "sha256:armv7",
  "platform" => { "os" => "linux", "architecture" => "arm", "variant" => "v7" }
}
output, error, status = Open3.capture3(
  env.merge("TEST_MANIFEST" => JSON.generate(manifest)),
  "bash", "-eo", "pipefail", "-c", stubbed_scan, chdir: "/"
)
fail!("inline scan accepted an unscanned runnable platform") if
  status.success? || !error.include?("beyond the requested set") || output.include?("trivy ")

puts "container workflow: ok"
