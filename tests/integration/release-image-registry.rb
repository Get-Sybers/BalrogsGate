# The steps of reusable-release-image.yml that touch a registry, run against a real one on this machine
# with the stand-in images and a stand-in template: what buildx and oras answer, print and copy is the point
# here, so nothing but the vulnerability scanner is a stand-in. What needs GitHub is not run: its question to
# the owner, the login, the signature and the attestation.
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

ROOT = File.expand_path("../..", __dir__)
WORKFLOW = YAML.safe_load_file(File.join(ROOT, ".github/workflows/reusable-release-image.yml"))
JOBS = WORKFLOW.fetch("jobs")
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
    # For a template it reports the packages of a whole Debian, or the gate would not believe it.
    packages = JSON.generate({ "Results" => [{ "Class" => "os-pkgs", "Target" => "debian", "Packages" => Array.new(150) { |number| { "Name" => "p#{number}" } } }] })
    File.write(File.join(bin, "trivy"), <<~BASH)
      #!/usr/bin/env bash
      if [[ "$1" == convert ]]; then echo '{"spdxVersion":"SPDX-2.3"}' > contents.spdx.json; exit; fi
      printf '%s\\n' "${@: -1}" >> #{dir}/scanned
      if [[ "$*" == *"--output scan.json"* ]]; then echo '#{packages}' > scan.json; fi
    BASH
    File.chmod(0o755, File.join(bin, "trivy"))
    step = lambda do |job, name, env, chdir = ROOT|
      body = JOBS.dig(job, "steps").find { |item| item["name"] == name }.fetch("run")
      output = File.join(dir, "output")
      File.write(output, "")
      full = { "PATH" => "#{bin}:#{ENV.fetch('PATH')}", "GITHUB_OUTPUT" => output, "GITHUB_STEP_SUMMARY" => File::NULL, "RUNNER_TEMP" => dir, "BUILDX_BUILDER" => BUILDER,
               "REGISTRY" => host, "GITHUB_REPOSITORY" => "Owner/Repo", "GITHUB_REF" => "refs/heads/main", "GITHUB_SHA" => "0" * 40, "GITHUB_RUN_ID" => "1", "GITHUB_RUN_ATTEMPT" => "1",
               "GITHUB_REPOSITORY_OWNER" => "Owner", "GITHUB_SERVER_URL" => "https://github.com", "KIND" => "image",
               "BAKE_FILE" => "tests/images/docker-bake.hcl", "VERSION_ARG" => "IMAGE_VERSION", "PLATFORMS" => "linux/amd64,linux/arm64" }.merge(env)
      out, err, status = Open3.capture3(full, "bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", body, chdir: chdir)
      [status.success?, File.read(output).lines.to_h { |line| line.chomp.split("=", 2) }, out + err]
    end
    digest_of = ->(ref) { docker("buildx", "imagetools", "inspect", "--builder", BUILDER, ref, "--format", "{{.Manifest.Digest}}") }

    { "base" => "false", "greeting" => "true" }.each do |target, latest|
      ok, named, out = step.call("ready", "Name the image and read its version", { "NEXT" => "release", "NAMES" => target })
      fail!("#{target}: name: #{out}") unless ok && named["image"] == "#{host}/owner/repo/#{target}" && named["version"].match?(/\Av0\.\d\.0\z/) && named["tag"] == "#{target}/#{named['version']}"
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
      ok, _, out = step.call("publish", "Give the scanned digest its version", env)
      fail!("#{target}: promote: #{out}") unless ok
      tags = JSON.parse(Open3.capture2("curl", "-fsS", "http://#{host}/v2/owner/repo/#{target}/tags/list").first).fetch("tags")
      wanted = [named["version"]] + (latest == "true" ? ["latest"] : [])
      fail!("#{target}: tags: #{tags}") unless tags.reject { |tag| tag.start_with?("ci-candidate-") }.sort == wanted.sort
      wanted.each { |tag| fail!("#{target}:#{tag} is not the scanned digest") unless digest_of.call("#{named['image']}:#{tag}") == built["digest"] }
      # The version is there now, and stays what it is.
      ok, _, out = step.call("ready", "Refuse a version that is published already", env)
      fail!("#{target}: a published version was let through: #{out}") if ok || !out.include?("is published already")
      ok, _, out = step.call("publish", "Give the scanned digest its version", env)
      fail!("#{target}: a published version was overwritten: #{out}") if ok || !out.include?("is published already")
    end

    # A template: its sealed file is the one layer of an image, and the image keeps its digest when it gets its version.
    unless system("oras", "version", out: File::NULL, err: File::NULL)
      # The workflow's own step, so its pins are tried as well. It installs into /usr/local/bin, on a runner.
      ok, _, out = step.call("candidate", "Install trivy and oras (checksums pinned)", WORKFLOW.fetch("env").transform_values(&:to_s).slice(*WORKFLOW["env"].keys.grep(/TRIVY|ORAS/)), dir)
      fail!("oras: #{out}") unless ok
    end
    caller_ = File.join(dir, "caller")
    work = File.join(caller_, "build/op-connect")
    FileUtils.mkdir_p(File.join(work, "rootfs/etc"))
    File.write(File.join(caller_, "galaxy.yml"), "namespace: get_sybers\nname: lxc\nlicense:\n  - AGPL-3.0-only\n")
    File.write(File.join(work, "rootfs/etc/made-by"), "a stand-in bake\n")
    file = "debian-13-op-connect_0.1.3_amd64.tar.zst"
    system("tar", "--zstd", "-cf", file, "-C", "rootfs", ".", chdir: work, exception: true)
    File.write(File.join(work, "#{file}.sha256"), Open3.capture2("sha256sum", file, chdir: work).first)
    env = { "KIND" => "template", "NAME" => "op-connect", "IMAGE" => "#{host}/owner/repo/op-connect", "VERSION" => "v0.1.3", "LATEST" => "false" }
    ok, pushed, out = step.call("candidate", "Push the sealed template as the candidate", env, caller_)
    fail!("template: candidate: #{out}") unless ok && pushed["digest"].to_s.match?(/\Asha256:[0-9a-f]{64}\z/)
    env["DIGEST"] = pushed["digest"]
    File.write(File.join(dir, "scanned"), "")
    ok, _, out = step.call("candidate", "Vulnerability gate for the template", env, caller_)
    fail!("template: scan: #{out}") unless ok && File.read(File.join(dir, "scanned")).strip == "#{env['IMAGE']}@#{env['DIGEST']}"
    ok, _, out = step.call("publish", "Give the scanned digest its version", env, caller_)
    fail!("template: publish: #{out}") unless ok && digest_of.call("#{env['IMAGE']}:v0.1.3") == env["DIGEST"]
    listed, = Open3.capture2("oras", "discover", "--format", "json", "#{env['IMAGE']}:v0.1.3")
    fail!("template: the list of its contents must hang on it: #{listed}") unless listed.include?("application/spdx+json")
    # Whoever pulls it gets the file system that was sealed.
    docker("pull", "#{env['IMAGE']}:v0.1.3")
    made = docker("create", "#{env['IMAGE']}:v0.1.3")
    inside, = Open3.capture2("docker", "cp", "#{made}:/etc/made-by", "-")
    docker("rm", made)
    fail!("template: the image does not hold what was baked") unless inside.include?("a stand-in bake")
    labels = JSON.parse(docker("image", "inspect", "--format", "{{json .Config.Labels}}", "#{env['IMAGE']}:v0.1.3"))
    fail!("template: labels: #{labels}") unless labels["com.get-sybers.template"] == "op-connect" && labels["org.opencontainers.image.version"] == "0.1.3"
    ok, _, out = step.call("ready", "Refuse a version that is published already", env, caller_)
    fail!("template: a published version was let through: #{out}") if ok || !out.include?("is published already")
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
