require "fileutils"
require "open3"
require "tmpdir"
require "yaml"

ROOT = File.expand_path("..", __dir__)
STAGE = YAML.safe_load_file(File.join(ROOT, ".github/workflows/reusable-release.yml"))
  .dig("jobs", "build", "steps").find { |step| step["name"] == "Stage the artifact with a checksum manifest" }.fetch("run")

Dir.mktmpdir("release-manifest-") do |dir|
  artifact = File.join(dir, "artifact")
  runner = File.join(dir, "runner")
  summary = File.join(dir, "summary")
  FileUtils.mkdir_p([artifact, runner])
  env = { "ARTIFACT" => artifact, "RUNNER_TEMP" => runner, "GITHUB_STEP_SUMMARY" => summary }
  stage = -> { Open3.capture3(env, "bash", "-e", "-o", "pipefail", "-c", STAGE).last.success? }
  reset = -> { FileUtils.rm_rf(File.join(runner, "release")) }

  raise "empty payload accepted" if stage.call
  reset.call
  File.write(File.join(artifact, ".hidden"), "payload")
  raise "valid payload rejected" unless stage.call
  _, _, status = Open3.capture3("sha256sum", "--check", "--strict", "SHA256SUMS", chdir: File.join(runner, "release"))
  raise "payload checksum failed" unless status.success?
  reset.call
  File.symlink(".hidden", File.join(artifact, "link"))
  raise "symlink accepted" if stage.call
end
puts "release manifest: ok"
