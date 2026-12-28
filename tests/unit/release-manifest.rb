require "fileutils"
require "open3"
require "tmpdir"
require "yaml"

ROOT = File.expand_path("../..", __dir__)
WORKFLOW = YAML.safe_load_file(File.join(ROOT, ".github/workflows/reusable-release.yml"))
STAGE = WORKFLOW.dig("jobs", "build", "steps").find { |step| step["name"] == "Stage the artifact with a checksum manifest" }.fetch("run")
raise "release queue must retain pending runs" unless WORKFLOW.dig("concurrency", "queue") == "max"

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
  File.write(File.join(artifact, "server"), "executable")
  File.chmod(0o755, File.join(artifact, "server"))
  raise "valid payload rejected" unless stage.call
  %w[deploy-staging deploy-production].each do |job|
    release = File.join(runner, "release")
    downloaded = File.join(runner, job)
    FileUtils.mkdir_p(downloaded)
    FileUtils.cp(File.join(release, "release-artifact.tar"), downloaded)
    verify = WORKFLOW.dig("jobs", job, "steps").find { |step| step["name"] == "Verify checksums" }.fetch("run")
    _, _, status = Open3.capture3("bash", "-e", "-o", "pipefail", "-c", verify, chdir: downloaded)
    raise "#{job}: payload checksum failed" unless status.success?
    raise "#{job}: a file whose name begins with a dot is lost" unless File.file?(File.join(downloaded, "payload/.hidden"))
    raise "#{job}: executable mode lost" unless File.executable?(File.join(downloaded, "payload/server"))
    File.write(File.join(downloaded, "payload/server"), "tampered")
    _, _, status = Open3.capture3("sha256sum", "--check", "--strict", "SHA256SUMS", chdir: downloaded)
    raise "#{job}: modified payload accepted" if status.success?
  end
  reset.call
  File.symlink(".hidden", File.join(artifact, "link"))
  raise "symlink accepted" if stage.call
end
puts "release manifest: ok"
