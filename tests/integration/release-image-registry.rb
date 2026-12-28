# The steps of reusable-release-image.yml against a real registry on this machine: what buildx, oras and the scanner make of an
# image in a folder is the point here. Left out is what needs GitHub, and the scanner's list of known holes, a large download.
REGISTRY_IMAGE = "docker.io/library/registry:3.0.0@sha256:6c5666b861f3505b116bb9aa9b25175e71210414bd010d92035ff64018f9457e".freeze
require "fileutils"
require "json"
require "net/http"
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
# What the workflow builds with, and hands from its first job to the one that builds.
TOOLS = File.readlines(File.join(ROOT, ".github/release-images/Dockerfile")).grep(/\AFROM /).to_h { |line| line.split.values_at(3, 1) }.freeze

def fail!(message) = raise(message)
def docker(*args)
  out, err, status = Open3.capture3("docker", *args)
  fail!("docker #{args.join(' ')}: #{err}") unless status.success?
  out.strip
end

registry = docker("run", "--detach", "--rm", "--publish", "127.0.0.1::5000", REGISTRY_IMAGE)
begin
  host = "localhost:#{docker('port', registry, '5000/tcp')[/:(\d+)\s*\z/, 1]}"
  docker("buildx", "create", "--name", BUILDER, "--driver", "docker-container", "--driver-opt", "network=host,image=#{TOOLS.fetch('buildkit')}")
  Dir.mktmpdir("release-image-registry-") do |dir|
    bin, builds, publishes = %w[bin builds publishes].map { |name| File.join(dir, name).tap { |path| FileUtils.mkdir_p(path) } }
    # The job that builds has a machine of its own, and so has the job that publishes: it gets the one file and nothing else,
    # not even a builder.
    step = lambda do |job, name, env, chdir = ROOT|
      body = JOBS.dig(job, "steps").find { |item| item["name"] == name }.fetch("run")
      output = File.join(dir, "output")
      File.write(output, "")
      full = { "PATH" => "#{bin}:#{ENV.fetch('PATH')}", "GITHUB_OUTPUT" => output, "GITHUB_STEP_SUMMARY" => File::NULL, "RUNNER_TEMP" => job == "publish" ? publishes : builds,
               "REGISTRY" => host, "GITHUB_REPOSITORY" => "Owner/Repo", "GITHUB_REF" => "refs/heads/main", "GITHUB_SHA" => "0" * 40, "GITHUB_RUN_ID" => "1", "GITHUB_RUN_ATTEMPT" => "1",
               "GITHUB_REPOSITORY_OWNER" => "Owner", "GITHUB_SERVER_URL" => "https://github.com", "KIND" => "image",
               "BAKE_FILE" => "tests/images/docker-bake.hcl", "VERSION_ARG" => "IMAGE_VERSION", "PLATFORMS" => "linux/amd64,linux/arm64", "SBOM" => TOOLS.fetch("sbom") }
      full["BUILDX_BUILDER"] = BUILDER unless job == "publish"
      out, err, status = Open3.capture3(full.merge(env), "bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", body, chdir: chdir)
      [status.success?, File.read(output).lines.to_h { |line| line.chomp.split("=", 2) }, out + err]
    end
    # The workflow's own steps, so its pins are tried as well. They install into /usr/local/bin, on a runner.
    { "trivy" => ["build", "Install trivy (checksum pinned)", "--version"], "oras" => ["publish", "Install oras (checksum pinned)", "version"] }.each do |tool, (job, name, ask)|
      next if system(tool, ask, out: File::NULL, err: File::NULL)
      ok, _, out = step.call(job, name, WORKFLOW.fetch("env").transform_values(&:to_s).slice(*WORKFLOW["env"].keys.grep(/TRIVY|ORAS/)), dir)
      fail!("#{tool}: #{out}") unless ok
    end
    scanner = Open3.capture2("bash", "-c", "command -v trivy").first.strip
    File.write(File.join(bin, "trivy"), <<~BASH)
      #!/usr/bin/env bash
      set -euo pipefail
      asked=()
      for word in "$@"; do asked+=("${word/#vuln/license}"); done
      if [[ "$1" == image ]]; then
        printf '%s\\n' "${@: -1}" >> #{dir}/scanned
        [[ " $* " == *" --scanners "* ]] || asked+=(--scanners license)
      fi
      exec #{scanner} "${asked[@]}"
    BASH
    File.chmod(0o755, File.join(bin, "trivy"))
    scanned = lambda do |&scan|
      File.write(File.join(dir, "scanned"), "")
      [scan.call, File.read(File.join(dir, "scanned")).lines.map(&:chomp)]
    end
    tags_of = lambda do |image|
      answer = Net::HTTP.get_response(URI("http://#{image.sub('/', '/v2/')}/tags/list"))
      answer.is_a?(Net::HTTPNotFound) ? [] : JSON.parse(answer.body).fetch("tags").sort
    end
    # From the one machine to the other goes one file.
    hand_on = lambda do |env, chdir = ROOT|
      fail!("#{env['IMAGE']}: something is in the registry before the owner was asked: #{tags_of.call(env['IMAGE'])}") unless tags_of.call(env["IMAGE"]).empty?
      ok, _, out = step.call("build", "Put it into one file, and say what it is", env, chdir)
      fail!("#{env['IMAGE']}: one file: #{out}") unless ok && out.include?("Built and scanned `#{env['IMAGE']}:#{env['VERSION']}`, which is `#{env['DIGEST']}`. Nothing is published yet.")
      FileUtils.mv(File.join(builds, env["FILE"]), publishes)
      [builds, publishes].each { |machine| (Dir.children(machine) - [env["FILE"]]).each { |name| FileUtils.rm_r(File.join(machine, name)) } }
      ok, _, out = step.call("publish", "It is the one that was scanned", env, chdir)
      fail!("#{env['IMAGE']}: the scanned image was refused: #{out}") unless ok
    end
    digest_of = ->(ref) { docker("buildx", "imagetools", "inspect", "--builder", BUILDER, ref, "--format", "{{.Manifest.Digest}}") }

    { "base" => "false", "greeting" => "true" }.each do |target, latest|
      ok, named, out = step.call("ready", "Name the image and read its version", { "NEXT" => "release", "NAMES" => target })
      fail!("#{target}: name: #{out}") unless ok && named["image"] == "#{host}/owner/repo/#{target}" && named["version"].match?(/\Av0\.\d\.\d\z/) && named["tag"] == "#{target}/#{named['version']}"
      env = { "BAKE_TARGET" => target, "IMAGE" => named["image"], "VERSION" => named["version"], "LATEST" => latest, "FILE" => "release-#{target}.tar" }
      # Nothing is there yet: the registry has never heard of the image, let alone the version.
      ok, _, out = step.call("ready", "Refuse a version that is published already", env)
      fail!("#{target}: a version nobody published was refused: #{out}") unless ok
      ok, built, out = step.call("build", "Build the image from the caller's Bake target", env)
      fail!("#{target}: build: #{out}") unless ok && built["digest"].to_s.match?(/\Asha256:[0-9a-f]{64}\z/)
      env["DIGEST"] = built["digest"]
      parts = JSON.parse(File.read(File.join(builds, "release/layout/blobs/sha256", built["digest"].delete_prefix("sha256:")))).fetch("manifests")
      described = parts.count { |part| part.dig("annotations", "vnd.docker.reference.type") == "attestation-manifest" }
      fail!("#{target}: each platform must come with its provenance and SBOM: #{parts}") unless described == 2 && parts.size == 4
      (ok, _, out), read = scanned.call { step.call("build", "Vulnerability gate for each platform digest", env) }
      wanted = parts.reject { |part| part.dig("platform", "os") == "unknown" }.map { |part| "#{builds}/platforms@#{part['digest']}" }
      fail!("#{target}: both platforms must be scanned by digest: #{read}\n#{out}") unless ok && read.sort == wanted.sort && wanted.size == 2
      FileUtils.rm_r(File.join(builds, "platforms"))
      ok, _, out = step.call("build", "Vulnerability gate for each platform digest", env.merge("PLATFORMS" => "linux/amd64"))
      fail!("#{target}: a platform nobody asked to scan passed: #{out}") if ok || !out.include?("beyond the requested set")
      hand_on.call(env)
      ok, _, out = step.call("publish", "Publish the scanned digest under its version", env)
      fail!("#{target}: publish: #{out}") unless ok
      wanted = ([named["version"]] + (latest == "true" ? ["latest"] : [])).sort
      fail!("#{target}: tags: #{tags_of.call(named['image'])}") unless tags_of.call(named["image"]) == wanted
      wanted.each { |tag| fail!("#{target}:#{tag} is not the scanned digest") unless digest_of.call("#{named['image']}:#{tag}") == built["digest"] }
      # The version is there now, and stays what it is.
      ok, _, out = step.call("ready", "Refuse a version that is published already", env)
      fail!("#{target}: a published version was let through: #{out}") if ok || !out.include?("is published already")
      ok, _, out = step.call("publish", "Publish the scanned digest under its version", env)
      fail!("#{target}: a published version was overwritten: #{out}") if ok || !out.include?("is published already")
    end

    # A template: its sealed file is the one layer of an image, and the image keeps its digest when it gets its version.
    caller_ = File.join(dir, "caller")
    work = File.join(caller_, "build/op-connect")
    FileUtils.mkdir_p(File.join(work, "rootfs/etc"))
    File.write(File.join(caller_, "galaxy.yml"), "namespace: get_sybers\nname: lxc\nlicense:\n  - AGPL-3.0-only\n")
    File.write(File.join(work, "rootfs/etc/made-by"), "a stand-in bake\n")
    # As many packages as a whole Debian has at least, or the gate would not believe the scan.
    FileUtils.mkdir_p(File.join(work, "rootfs/var/lib/dpkg"))
    File.write(File.join(work, "rootfs/etc/os-release"), "ID=debian\nVERSION_ID=\"13\"\n")
    File.write(File.join(work, "rootfs/etc/debian_version"), "13.1\n")
    File.write(File.join(work, "rootfs/var/lib/dpkg/status"), (1..150).map { |number| "Package: stand-in-#{number}\nStatus: install ok installed\nArchitecture: amd64\nVersion: 1.0-#{number}\n" }.join("\n"))
    file = "debian-13-op-connect_0.1.3_amd64.tar.zst"
    system("tar", "--zstd", "-cf", file, "-C", "rootfs", ".", chdir: work, exception: true)
    File.write(File.join(work, "#{file}.sha256"), Open3.capture2("sha256sum", file, chdir: work).first)
    env = { "KIND" => "template", "NAME" => "op-connect", "IMAGE" => "#{host}/owner/repo/op-connect", "VERSION" => "v0.1.3", "LATEST" => "false", "FILE" => "release-op-connect.tar" }
    ok, made, out = step.call("build", "Make an image of the sealed template", env, caller_)
    fail!("template: build: #{out}") unless ok && made["digest"].to_s.match?(/\Asha256:[0-9a-f]{64}\z/)
    env["DIGEST"] = made["digest"]
    (ok, _, out), read = scanned.call { step.call("build", "Vulnerability gate for the template", env, caller_) }
    fail!("template: scan: #{out}") unless ok && read == ["#{builds}/release/layout@#{env['DIGEST']}"]
    hand_on.call(env, caller_)
    ok, _, out = step.call("publish", "Publish the scanned digest under its version", env, caller_)
    fail!("template: publish: #{out}") unless ok && digest_of.call("#{env['IMAGE']}:v0.1.3") == env["DIGEST"] && tags_of.call(env["IMAGE"]) == ["v0.1.3"]
    ok, _, out = step.call("publish", "Put the list of what is in the template beside it", env, File.join(publishes, "release"))
    fail!("template: list: #{out}") unless ok
    found = JSON.parse(Open3.capture2("oras", "discover", "--format", "json", "#{env['IMAGE']}:v0.1.3").first)["referrers"].to_a.find { |item| item["artifactType"] == "application/spdx+json" }
    fail!("template: the list of its contents must hang on it") unless found
    system("oras", "pull", "--output", File.join(dir, "list"), "#{env['IMAGE']}@#{found['digest']}", out: File::NULL, exception: true)
    fail!("template: the list must name what is in it") unless File.read(File.join(dir, "list/contents.spdx.json")).include?("stand-in-150")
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
