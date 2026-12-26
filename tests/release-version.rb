# reusable-release-version.yml: the newest version section of the changelog is
# released once, on the default branch, and only where the caller lets it.
# The steps are run here against a stand-in `gh`.
require "fileutils"
require "open3"
require "tmpdir"
require "yaml"

ROOT = File.expand_path("..", __dir__)
WORKFLOW = YAML.safe_load_file(File.join(ROOT, ".github/workflows/reusable-release-version.yml"))
JOB = WORKFLOW.dig("jobs", "release")
STEPS = JOB.fetch("steps")

def fail!(message) = raise(message)
def script(name) = STEPS.find { |step| step["name"] == name }&.fetch("run") || fail!("no step #{name}")

# Shape: the job holds what its caller grants and nothing of its own, so a caller that grants
# `contents: read` gets a run that cannot release.
fail!("the workflow and its job must declare no permission: the caller's grant is the limit") if WORKFLOW.key?("permissions") || JOB.key?("permissions")
inputs = (WORKFLOW["on"] || WORKFLOW[true]).dig("workflow_call", "inputs")
fail!("publish must be a boolean that is on by default") unless inputs.dig("publish", "type") == "boolean" && inputs.dig("publish", "default") == true
fail!("the changelog must default to CHANGELOG.md") unless inputs.dig("changelog", "default") == "CHANGELOG.md"
STEPS.each { |step| fail!("#{step['name']}: an input must reach a script through env") if step["run"].to_s.include?("${{") }
checkout = STEPS.find { |step| step["uses"].to_s.start_with?("actions/checkout@") }
fail!("the checkout must not keep the token") unless checkout.dig("with", "persist-credentials") == false
guard = STEPS.first
fail!("the first step must refuse to publish from another ref") unless guard["name"] == "Only the default branch is released" && guard["if"] == "inputs.publish"
fail!("the token must reach the last step alone") unless STEPS.select { |step| step.dig("env", "GH_TOKEN") }.map { |step| step["name"] } == ["Tag and release the version unless its tag is there"]

def run_step(name, env, files: {}, gh: nil)
  Dir.mktmpdir("release-version-") do |dir|
    repo = File.join(dir, "repo")
    bin = File.join(dir, "bin")
    calls = File.join(dir, "calls")
    output = File.join(dir, "output")
    FileUtils.mkdir_p([repo, bin])
    [calls, output].each { |file| File.write(file, "") }
    files.each do |path, body|
      FileUtils.mkdir_p(File.join(repo, File.dirname(path)))
      File.write(File.join(repo, path), body)
    end
    File.write(File.join(dir, "release-notes.md"), "- the notes\n")
    # The stand-in records each call and answers the tag look-up as the case says.
    File.write(File.join(bin, "gh"), <<~BASH)
      #!/usr/bin/env bash
      printf '%s\\n' "$*" >> #{calls}
      if [[ "$1" == api ]]; then
        #{gh || 'echo "{}"; exit 0'}
      fi
    BASH
    File.chmod(0o755, File.join(bin, "gh"))
    full = { "PATH" => "#{bin}:#{ENV.fetch('PATH')}", "RUNNER_TEMP" => dir, "GITHUB_OUTPUT" => output, "GITHUB_STEP_SUMMARY" => File::NULL,
             "GITHUB_REPOSITORY" => "Owner/Repo", "GITHUB_SHA" => "abc123", "GITHUB_REF" => "refs/heads/main" }.merge(env)
    out, err, status = Open3.capture3(full, "bash", "--noprofile", "--norc", "-e", "-o", "pipefail", "-c", script(name), chdir: repo)
    notes = File.join(dir, "release-notes.md")
    { ok: status.success?, out: out + err, calls: File.read(calls).lines.map(&:chomp), output: File.read(output), notes: File.read(notes) }
  end
end

# The default branch alone is released.
guarded = ->(env) { run_step("Only the default branch is released", env)[:ok] }
fail!("guard: the default branch was refused") unless guarded.call("DEFAULT_BRANCH" => "main")
fail!("guard: another branch was accepted") if guarded.call("DEFAULT_BRANCH" => "main", "GITHUB_REF" => "refs/heads/topic")
fail!("guard: a tag was accepted") if guarded.call("DEFAULT_BRANCH" => "main", "GITHUB_REF" => "refs/tags/main")
fail!("guard: an unknown default branch was accepted") if guarded.call("DEFAULT_BRANCH" => "")

# Reading: the newest version section, its notes, and the files that carry the version with it.
CHANGELOG = <<~MD
  # Changelog

  ## [Unreleased]

  - not yet

  ## [1.4.0] - 2026-12-25

  - the first line
  - the second line

  ### Fixed

  - a fix

  ## [1.3.9] - 2026-12-01

  - older
MD
read = ->(files, names = "", changelog = "CHANGELOG.md") { run_step("Read the version and its notes", { "CHANGELOG" => changelog, "NAMES" => names }, files: files) }
result = read.call("CHANGELOG.md" => CHANGELOG)
fail!("read: #{result[:out]}") unless result[:ok] && result[:output] == "version=1.4.0\n"
fail!("read: the notes are the section's own text: #{result[:notes].inspect}") unless
  result[:notes] == "\n- the first line\n- the second line\n\n### Fixed\n\n- a fix\n\n"
result = read.call({ "docs/HISTORY.md" => CHANGELOG }, "", "docs/HISTORY.md")
fail!("read: a changelog at another path: #{result[:out]}") unless result[:ok] && result[:output] == "version=1.4.0\n"
{ "no changelog" => {}, "no version section" => { "CHANGELOG.md" => "# Changelog\n\n## [Unreleased]\n" },
  "a version that is not X.Y.Z" => { "CHANGELOG.md" => "## [Unreleased]\n\n## [1.4] - 2026-12-25\n\n## [1.3.9] - 2026-12-01\n" },
  "a version with a suffix" => { "CHANGELOG.md" => "## [1.4.0-rc1] - 2026-12-25\n" } }.each do |name, files|
  result = read.call(files)
  fail!("read: #{name} was accepted") if result[:ok] || !result[:out].include?("::error::") || result[:output] != ""
end
go_file = ->(version) { "package x\n\n// Version is the release.\nconst Version = \"#{version}\"\n" }
result = read.call({ "CHANGELOG.md" => CHANGELOG, "x.go" => go_file.call("1.4.0"), "galaxy.yml" => "version: 1.4.0\n" }, "x.go\n\ngalaxy.yml\n")
fail!("read: files that carry the version were rejected: #{result[:out]}") unless result[:ok]
{ "an older version" => "1.3.9", "a longer version" => "11.4.0", "a version that only starts the same" => "1.4.01", "a newer version" => "1.5.0" }.each do |name, version|
  result = read.call({ "CHANGELOG.md" => CHANGELOG, "x.go" => go_file.call(version) }, "x.go")
  fail!("read: a file carrying #{name} was accepted") if result[:ok] || result[:output] != ""
  fail!("read: the file must be named: #{result[:out]}") unless result[:out].include?("It is this file: x.go")
end
fail!("read: a named file that is not there was accepted") if read.call({ "CHANGELOG.md" => CHANGELOG }, "missing.go")[:ok]

# Go finds a version by the major version at the end of the module's path, and a release cannot be changed.
major = ->(version, path) { read.call("CHANGELOG.md" => CHANGELOG.sub("1.4.0", version), "go.mod" => "module #{path}\n\ngo 1.22\n") }
[["1.4.0", "github.com/Owner/Repo"], ["0.4.0", "github.com/Owner/Repo"], ["2.0.0", "github.com/Owner/Repo/v2"],
 ["12.1.0", "github.com/Owner/Repo/v12"], ["3.0.0", '"github.com/Owner/Repo/v3" // quoted']].each do |version, path|
  result = major.call(version, path)
  fail!("read: #{version} of #{path} was rejected: #{result[:out]}") unless result[:ok] && result[:output] == "version=#{version}\n"
end
[["2.0.0", "github.com/Owner/Repo"], ["3.0.0", "github.com/Owner/Repo/v2"], ["1.4.0", "github.com/Owner/Repo/v2"], ["0.4.0", "github.com/Owner/Repo/v3"]].each do |version, path|
  result = major.call(version, path)
  fail!("read: #{version} of #{path}, which Go would not find, was accepted") if result[:ok] || result[:output] != "" || !result[:out].include?("Go would not find version #{version}")
end

# Releasing: once, on this run's commit, and never on an answer that is not a clear "not found".
NOT_FOUND = 'echo "gh: Not Found (HTTP 404)" >&2; exit 1'
release = ->(env = {}, gh = NOT_FOUND) { run_step("Tag and release the version unless its tag is there", { "VERSION" => "1.4.0", "PUBLISH" => "true" }.merge(env), gh: gh) }
result = release.call
fail!("release: #{result[:out]}") unless result[:ok]
fail!("release: the tag must be looked up, then made on this commit with the notes: #{result[:calls]}") unless
  result[:calls][0] == "api repos/Owner/Repo/git/ref/tags/v1.4.0" && result[:calls].size == 2 &&
  result[:calls][1].start_with?("release create v1.4.0 --repo Owner/Repo --target abc123 --title v1.4.0 --notes-file ") &&
  result[:calls][1].end_with?("/release-notes.md --generate-notes")
result = release.call({}, nil)
fail!("release: a tag that is there must not be released again: #{result[:calls]}") unless result[:ok] && result[:calls].size == 1 && result[:out].include?("already there")
result = release.call({}, 'echo "gh: Server Error (HTTP 502)" >&2; exit 1')
fail!("release: an answer that is no clear 'not found' must fail and release nothing: #{result[:calls]}") if result[:ok] || result[:calls].size != 1
result = release.call("PUBLISH" => "false")
fail!("release: with publish off nothing is made: #{result[:calls]}") unless result[:ok] && result[:calls].size == 1 && result[:out].include?("a run that publishes releases it")

puts "release version: ok"
