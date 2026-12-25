# The steps of reusable-release-image.yml that touch a registry, run against a real one on this machine
# with the stand-in images: what buildx answers, prints and copies is the point here, so nothing but the
# vulnerability scanner is a stand-in. The login and the attestation need GHCR and are not run.
REGISTRY_IMAGE = "docker.io/library/registry:3.0.0@sha256:6c5666b861f3505b116bb9aa9b25175e71210414bd010d92035ff64018f9457e".freeze
require "fileutils"
require "json"
require "open3"
require "tmpdir"
require "yaml"

unless system("docker", "version", out: File::NULL, err: File::NULL)
  raise "CI has to run this test, and there is no docker" if ENV["CI"]
  puts "release image, real registry: NOT RUN, there is no docker here"
  exit 0
end

ROOT = File.expand_path("..", __dir__)
JOBS = YAML.safe_load_file(File.join(ROOT, ".github/workflows/reusable-release-image.yml")).fetch("jobs")
BUILDER = "release-image-test-#{Process.pid}".freeze

def fail!(message) = raise(message)
def docker(*args)
  out, err, status = Open3.capture3("docker", *args)
  fail!("docker #{args.join(' ')}: #{err}") unless status.success?
  out.strip
end

registry = docker("run", "--detach", "--rm", "--publish", "127.0.0.1::5000", REGISTRY_IMAGE)
begin
  host = "localhost:#{docker('port', registry, '5000/tcp')[/:(\d+)\s*\z/, 1]}"
  docker("buildx", "create", "--name", BUILDER, "--driver", "docker-container", "--driver-opt", "network=host")
  Dir.mktmpdir("release-image-registry-") do |dir|
    bin = File.join(dir, "bin")
    FileUtils.mkdir_p(bin)
    File.write(File.join(bin, "trivy"), "#!/usr/bin/env bash\nprintf '%s\\n' \"${@: -1}\" >> #{dir}/scanned\n")
    File.chmod(0o755, File.join(bin, "trivy"))
    step = lambda do |job, name, env|
      body = JOBS.dig(job, "steps").find { |item| item["name"] == name }.fetch("run")
      output = File.join(dir, "output")
      File.write(output, "")
      full = { "PATH" => "#{bin}:#{ENV.fetch('PATH')}", "GITHUB_OUTPUT" => output, "GITHUB_STEP_SUMMARY" => File::NULL, "RUNNER_TEMP" => dir, "BUILDX_BUILDER" => BUILDER,
               "REGISTRY" => host, "GITHUB_REPOSITORY" => "Owner/Repo", "GITHUB_REF" => "refs/heads/main", "GITHUB_SHA" => "0" * 40, "GITHUB_RUN_ID" => "1", "GITHUB_RUN_ATTEMPT" => "1",
               "BAKE_FILE" => "tests/images/docker-bake.hcl", "DEFAULT_BRANCH" => "main", "VERSION_ARG" => "IMAGE_VERSION", "PLATFORMS" => "linux/amd64,linux/arm64", "TAGS" => "" }.merge(env)
      out, err, status = Open3.capture3(full, "bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", body, chdir: ROOT)
      [status.success?, File.read(output).lines.to_h { |line| line.chomp.split("=", 2) }, out + err]
    end
    digest_of = ->(ref) { docker("buildx", "imagetools", "inspect", "--builder", BUILDER, ref, "--format", "{{.Manifest.Digest}}") }

    { "base" => "false", "greeting" => "true" }.each do |target, latest|
      ok, named, out = step.call("ready", "Name the image and read its version", { "BAKE_TARGET" => target, "NAME" => target })
      fail!("#{target}: name: #{out}") unless ok && named["image"] == "#{host}/owner/repo/#{target}" && named["version"].match?(/\Av0\.\d\.0\z/)
      env = { "BAKE_TARGET" => target, "IMAGE" => named["image"], "VERSION" => named["version"], "LATEST" => latest }
      # Nothing is there yet: the registry has never heard of the image, let alone the version.
      ok, _, out = step.call("ready", "Refuse a version that is published already", env)
      fail!("#{target}: a version nobody published was refused: #{out}") unless ok
      ok, built, out = step.call("candidate", "Build the candidate from the caller's Bake target", env)
      fail!("#{target}: candidate: #{out}") unless ok && built["digest"].to_s.match?(/\Asha256:[0-9a-f]{64}\z/)
      env["DIGEST"] = built["digest"]
      File.write(File.join(dir, "scanned"), "")
      ok, _, out = step.call("candidate", "Vulnerability gate for each platform digest", env)
      scanned = File.read(File.join(dir, "scanned")).lines.map(&:chomp)
      fail!("#{target}: both platforms must be scanned by digest: #{scanned}\n#{out}") unless ok && scanned.size == 2 && scanned.uniq.size == 2 && scanned.all? { |ref| ref.start_with?("#{named['image']}@sha256:") }
      ok, _, out = step.call("candidate", "Vulnerability gate for each platform digest", env.merge("PLATFORMS" => "linux/amd64"))
      fail!("#{target}: a platform nobody asked to scan passed: #{out}") if ok || !out.include?("beyond the requested set")
      ok, _, out = step.call("publish", "Promote the exact scanned digest to its release tags", env)
      fail!("#{target}: promote: #{out}") unless ok
      tags = JSON.parse(Open3.capture2("curl", "-fsS", "http://#{host}/v2/owner/repo/#{target}/tags/list").first).fetch("tags")
      wanted = [named["version"]] + (latest == "true" ? ["latest"] : [])
      fail!("#{target}: tags: #{tags}") unless tags.reject { |tag| tag.start_with?("ci-candidate-") }.sort == wanted.sort
      wanted.each { |tag| fail!("#{target}:#{tag} is not the scanned digest") unless digest_of.call("#{named['image']}:#{tag}") == built["digest"] }
      # The version is there now, and stays what it is.
      ok, _, out = step.call("ready", "Refuse a version that is published already", env)
      fail!("#{target}: a published version was let through: #{out}") if ok || !out.include?("is published already")
      ok, _, out = step.call("publish", "Promote the exact scanned digest to its release tags", env)
      fail!("#{target}: a published version was overwritten: #{out}") if ok || !out.include?("is published already")
    end
  end
  # A registry that does not answer is no "not published".
  body = JOBS.dig("ready", "steps").find { |item| item["name"] == "Refuse a version that is published already" }.fetch("run")
  out, status = Open3.capture2e({ "IMAGE" => "localhost:1/owner/repo/base", "VERSION" => "v0.1.0" }, "bash", "-eo", "pipefail", "-c", body)
  fail!("a registry that does not answer let a release through: #{out}") if status.success? || !out.include?("Cannot tell whether")
ensure
  system("docker", "buildx", "rm", "--force", BUILDER, out: File::NULL, err: File::NULL)
  system("docker", "stop", registry, out: File::NULL, err: File::NULL)
end

puts "release image, real registry: ok"
