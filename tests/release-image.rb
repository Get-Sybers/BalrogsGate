# reusable-release-image.yml publishes the exact digest it scanned, for every platform that was asked for;
# an image's own version goes out once, from the default branch, and is never overwritten.
# The steps run here against stand-ins; tests/release-image-registry.rb runs them against a registry.
require "fileutils"
require "json"
require "open3"
require "tmpdir"
require "yaml"

ROOT = File.expand_path("..", __dir__)
WORKFLOW = YAML.safe_load_file(File.join(ROOT, ".github/workflows/reusable-release-image.yml"))
JOBS = WORKFLOW.fetch("jobs")
INPUTS = (WORKFLOW["on"] || WORKFLOW[true]).dig("workflow_call", "inputs")

def fail!(message) = raise(message)
def steps(job) = JOBS.fetch(job).fetch("steps")
def script(job, name) = steps(job).find { |step| step["name"] == name }&.fetch("run") || fail!("#{job}: no step #{name}")
def index(job, name) = steps(job).index { |step| step["name"] == name } || fail!("#{job}: no step #{name}")

# Shape: refusals come first and write nothing, the approval stands before the first write, and only the
# job that runs nothing of the caller's may sign.
fail!("the workflow must declare no permission") unless WORKFLOW["permissions"] == { "contents" => "none" }
{ "ready" => { "contents" => "read", "packages" => "read" }, "candidate" => { "contents" => "read", "packages" => "write" },
  "publish" => { "contents" => "read", "packages" => "write", "id-token" => "write", "attestations" => "write" } }.each do |job, permissions|
  fail!("#{job}: permissions must be #{permissions}") unless JOBS.fetch(job)["permissions"] == permissions
end
fail!("the candidate must wait for the refusals") unless JOBS.dig("candidate", "needs") == ["ready"]
fail!("publishing must wait for the scan") unless JOBS.dig("publish", "needs") == %w[ready candidate]
fail!("the approval must stand before the first write, and be asked for once") unless
  JOBS.dig("candidate", "environment") == "${{ inputs.environment }}" && JOBS.none? { |id, job| id != "candidate" && job.key?("environment") }
fail!("no job may be skipped by a condition: a release that does not run has to fail") if JOBS.any? { |_, job| job.key?("if") }
JOBS.each { |id, job| job.fetch("steps").each { |step| fail!("#{id}: an input must reach a script through env") if step["run"].to_s.match?(/\$\{\{\s*inputs/) } }
fail!("publish must not check the caller's files out or build") if steps("publish").any? { |step| step["uses"].to_s.match?(/checkout|build-push/) || step["run"].to_s.include?("bake") }
{ "image" => "", "version-arg" => "", "latest" => false, "environment" => "" }.each { |name, default| fail!("#{name} must be off by default") unless INPUTS.dig(name, "default") == default }
fail!("metadata-action must disable automatic latest") unless steps("publish").find { |step| step["id"] == "meta" }.dig("with", "flavor") == "latest=false"
build = script("candidate", "Build the candidate from the caller's Bake target")
fail!("the candidate must be pushed once, for the platforms asked for, with provenance and an SBOM") unless
  ["$BAKE_TARGET.platform=$platform", "$BAKE_TARGET.output=type=registry", "--push", "--provenance=mode=max", "--sbom=true"].all? { |part| build.include?(part) }
# Whether a version is published is asked twice in the same words: before anybody approves, and before the tag is made.
asked = script("ready", "Refuse a version that is published already")
fail!("the two questions whether a version is published must be the same") unless
  script("publish", "Promote the exact scanned digest to its release tags").gsub(/^  /, "").include?(asked)

def run_step(body, env, tools: {}, files: {})
  Dir.mktmpdir("release-image-") do |dir|
    repo, bin, output, calls = %w[repo bin output calls].map { |name| File.join(dir, name) }
    FileUtils.mkdir_p([repo, bin])
    [output, calls].each { |file| File.write(file, "") }
    files.each do |path, text|
      FileUtils.mkdir_p(File.join(repo, File.dirname(path)))
      File.write(File.join(repo, path), text)
    end
    tools.each do |name, text|
      File.write(File.join(bin, name), "#!/usr/bin/env bash\nprintf '%s\\n' \"$*\" >> #{calls}\n#{text}\n")
      File.chmod(0o755, File.join(bin, name))
    end
    full = { "PATH" => "#{bin}:#{ENV.fetch('PATH')}", "GITHUB_OUTPUT" => output, "GITHUB_STEP_SUMMARY" => File::NULL, "RUNNER_TEMP" => dir, "REGISTRY" => "ghcr.io",
             "GITHUB_REPOSITORY" => "Owner/Repo", "GITHUB_REF" => "refs/heads/main" }.merge(env)
    out, err, status = Open3.capture3(full, "bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", body, chdir: repo)
    { ok: status.success?, written: File.read(output).lines.to_h { |line| line.chomp.split("=", 2) }, calls: File.read(calls).lines.map(&:chomp), out: out + err }
  end
end

# A pull request never gets here.
event = ->(name) { run_step(script("ready", "Never for a pull request"), { "EVENT" => name })[:ok] }
%w[pull_request pull_request_target merge_group].each { |name| fail!("#{name} may not publish") if event.call(name) }
%w[push schedule workflow_dispatch].each { |name| fail!("#{name} was refused") unless event.call(name) }

# A tag is only published when its commit is on the default branch.
Dir.mktmpdir("release-image-ancestry-") do |dir|
  git = ->(*args) { system("git", "-C", dir, "-c", "user.name=t", "-c", "user.email=t@example.invalid", *args, out: File::NULL, err: File::NULL, exception: true) }
  system("git", "init", "-q", dir, exception: true)
  git.call("commit", "--allow-empty", "-qm", "base")
  git.call("update-ref", "refs/remotes/origin/default", "HEAD")
  check = -> { Open3.capture3({ "DEFAULT_BRANCH" => "default" }, "bash", "-e", "-c", script("ready", "Require tagged commit on the default branch"), chdir: dir).last.success? }
  fail!("a reachable tagged commit was refused") unless check.call
  git.call("commit", "--allow-empty", "-qm", "unreviewed")
  fail!("an unreachable tagged commit was accepted") if check.call
end
fail!("the ancestry must be asked of every tag, before the registry is") unless
  steps("ready")[index("ready", "Require tagged commit on the default branch")]["if"].include?("refs/tags/") &&
  index("ready", "Require tagged commit on the default branch") < index("ready", "Log in to the registry") && steps("ready").find { |step| step["name"] == "Checkout" }.dig("with", "fetch-depth") == 0

# The name and the version.
NAME = script("ready", "Name the image and read its version")
ONE = { "group" => { "default" => { "targets" => %w[one] } }, "target" => { "one" => { "context" => ".", "dockerfile" => "one/Dockerfile", "args" => { "REVISION" => "abc" } } } }.freeze
FILES = { "one/Dockerfile" => "ARG V=v1.2.3\nFROM scratch\nARG V\n" }.freeze
name = lambda do |env = {}, printed: ONE, files: FILES|
  run_step(NAME, { "BAKE_FILE" => "docker-bake.hcl", "BAKE_TARGET" => "one", "DEFAULT_BRANCH" => "main", "NAME" => "", "VERSION_ARG" => "" }.merge(env),
           tools: { "docker" => "cat <<'JSON'\n#{JSON.generate(printed)}\nJSON" }, files: files)
end
{ {} => ["ghcr.io/owner/repo", ""], { "NAME" => "one" } => ["ghcr.io/owner/repo/one", ""],
  { "NAME" => "my-tool_2.x", "VERSION_ARG" => "V" } => ["ghcr.io/owner/repo/my-tool_2.x", "v1.2.3"],
  # Tags from the Git ref may come from any ref the caller lets through; a version of its own only from the default branch.
  { "GITHUB_REF" => "refs/tags/v1.0.0" } => ["ghcr.io/owner/repo", ""] }.each do |env, (image, version)|
  result = name.call(env)
  fail!("name: #{env}: #{result}") unless result[:ok] && result[:written] == { "image" => image, "version" => version }
end
{ "a name with a path in it" => [{ "NAME" => "one/two" }, "one lower-case name"], "a name in capitals" => [{ "NAME" => "One" }, "one lower-case name"],
  "another branch" => [{ "VERSION_ARG" => "V", "GITHUB_REF" => "refs/heads/topic" }, "published from the default branch"],
  "a tag" => [{ "VERSION_ARG" => "V", "GITHUB_REF" => "refs/tags/main" }, "published from the default branch"],
  "an unknown default branch" => [{ "VERSION_ARG" => "V", "DEFAULT_BRANCH" => "", "GITHUB_REF" => "refs/heads/" }, "published from the default branch"],
  "a malformed argument" => [{ "VERSION_ARG" => "V$(id)" }, "the name of a build argument"] }.each do |what, (env, message)|
  result = name.call(env)
  fail!("name: #{what} was accepted: #{result}") if result[:ok] || !result[:written].empty? || !result[:out].include?(message)
end
group = { "group" => { "default" => { "targets" => %w[all] }, "all" => { "targets" => %w[one two] } }, "target" => { "one" => {}, "two" => {} } }
default = { "group" => { "default" => { "targets" => %w[one two] } }, "target" => { "one" => {}, "two" => {} } }
{ "all" => group, "default" => default }.each do |target, printed|
  result = name.call({ "BAKE_TARGET" => target }, printed: printed)
  fail!("name: the group #{target} was accepted: #{result}") if result[:ok] || !result[:out].include?("one call publishes one image")
end
{ "no version" => "FROM scratch\n", "a version that is none" => "ARG V=1.2.3\n" }.each do |what, text|
  result = name.call({ "VERSION_ARG" => "V" }, files: { "one/Dockerfile" => text })
  fail!("name: #{what} was accepted") if result[:ok] || !result[:out].include?("has to hold its version")
end
overridden = JSON.parse(JSON.generate(ONE)).tap { |bake| bake["target"]["one"]["args"]["V"] = "v9.9.9" }
result = name.call({ "VERSION_ARG" => "V" }, printed: overridden)
fail!("name: a Bake file that gives the version was accepted") if result[:ok] || !result[:out].include?("a value of its own")

# Published already, not published, and no clear answer.
IMAGE = { "IMAGE" => "ghcr.io/owner/repo/one", "VERSION" => "v1.2.3" }.freeze
MISSING = 'echo "ERROR: ghcr.io/owner/repo/one:v1.2.3: not found" >&2; exit 1'
refuse = ->(answer) { run_step(asked, IMAGE, tools: { "docker" => answer }) }
fail!("a version that is not there was refused") unless refuse.call(MISSING)[:ok]
result = refuse.call("echo there")
fail!("a published version was let through") if result[:ok] || !result[:out].include?("is published already")
["echo 'ERROR: failed to authorize: 403 Forbidden' >&2; exit 1", "echo 'ERROR: dial tcp: lookup ghcr.io: no such host' >&2; exit 1", "exit 1"].each do |answer|
  result = refuse.call(answer)
  fail!("an unclear answer was taken for a missing version: #{answer}") if result[:ok] || !result[:out].include?("Cannot tell whether")
end

# Promotion: the scanned digest, under the version, and under latest only where the caller asked.
PROMOTE = script("publish", "Promote the exact scanned digest to its release tags")
promote = lambda do |env = {}, digest: "sha256:scanned", there: false|
  docker = <<~BASH
    case "$*" in
      "buildx imagetools inspect ghcr.io/owner/repo/one:v1.2.3") #{there ? 'exit 0' : MISSING} ;;
      *--format*) echo "#{digest}" ;;
    esac
  BASH
  run_step(PROMOTE, IMAGE.merge("DIGEST" => "sha256:scanned", "LATEST" => "false", "TAGS" => "").merge(env), tools: { "docker" => docker })
end
created = ->(result) { result[:calls].grep(/imagetools create/).map { |call| call[/--tag (\S+)/, 1] } }
result = promote.call
fail!("promote: #{result}") unless result[:ok] && created.call(result) == ["ghcr.io/owner/repo/one:v1.2.3"] && result[:calls].grep(/create/).all? { |call| call.end_with?(" ghcr.io/owner/repo/one@sha256:scanned") }
result = promote.call({ "LATEST" => "true" })
fail!("promote: latest: #{result}") unless result[:ok] && created.call(result) == ["ghcr.io/owner/repo/one:v1.2.3", "ghcr.io/owner/repo/one:latest"]
result = promote.call(there: true)
fail!("promote: a version published meanwhile was overwritten") if result[:ok] || !created.call(result).empty?
result = promote.call(digest: "sha256:another")
fail!("promote: another digest than the scanned one passed") if result[:ok]
result = promote.call({ "VERSION" => "", "TAGS" => "ghcr.io/owner/repo:main\nghcr.io/owner/repo:latest" })
fail!("promote: tags from the Git ref: #{result}") unless result[:ok] && created.call(result) == ["ghcr.io/owner/repo:main", "ghcr.io/owner/repo:latest"]
result = promote.call({ "VERSION" => "", "TAGS" => "" })
fail!("promote: no tag at all passed") if result[:ok]

# The candidate's manifest: every platform asked for is scanned by its digest, and none beyond them is there.
SCAN = script("candidate", "Vulnerability gate for each platform digest")
fail!("the scan must inspect and scan platform digests") unless SCAN.include?("imagetools inspect --raw") && SCAN.include?("trivy image")
manifest = {
  "manifests" => [
    { "digest" => "sha256:amd64", "platform" => { "os" => "linux", "architecture" => "amd64" } },
    { "digest" => "sha256:arm64", "platform" => { "os" => "linux", "architecture" => "arm64", "variant" => "v8" } },
    { "digest" => "sha256:attestation", "platform" => { "os" => "unknown", "architecture" => "unknown" } }
  ]
}
stubbed_scan = <<~BASH + SCAN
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

puts "release image: ok"
