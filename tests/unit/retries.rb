# What a workflow fetches is fetched again when a connection drops: GitHub, Go's proxy, Ansible Galaxy and the
# registries each fail for a moment now and then, and no check may turn red for that.
require "fileutils"
require "open3"
require "tmpdir"
require "yaml"

ROOT = File.expand_path("../..", __dir__)
def fail!(message) = raise(message)
WORKFLOWS = Dir[File.join(ROOT, ".github/workflows/*.yml")].to_h { |file| [File.basename(file), YAML.safe_load_file(file)["jobs"]] }

# pip and actions/checkout try again by themselves, and tests/lint/hierarchy.rb holds each curl to it.
FETCHES = /^\s*(?:if |\()*(?:cd \S+ && )?(?:[A-Z]+=\S+ )*(?:go install|go mod download|(?:\S*\/)?ansible-galaxy (?:collection|role) install|docker buildx bake(?!.*--print)) /
AGAIN = /for (?:attempt|pause) in |is tried once more/
fetching = 0
WORKFLOWS.each do |file, jobs|
  jobs.each do |id, job|
    Array(job["steps"]).each do |step|
      script = step["run"].to_s.gsub("\\\n", " ").lines.grep_v(/^\s*(?:#|echo )/).join
      next unless script.match?(FETCHES)
      fetching += 1
      fail!("#{file}: #{id}: #{step['name']}: a fetch that fails once has to be tried again") unless step["run"].match?(AGAIN)
    end
    # A checkout tries three times and waits up to 135 seconds for each connection.
    next unless Array(job["steps"]).any? { |step| step["uses"].to_s.start_with?("actions/checkout@") }
    minutes = job["timeout-minutes"]
    fail!("#{file}: #{id}: #{minutes} minutes end a checkout before its third try") if minutes.is_a?(Integer) && minutes < 10
  end
end
fail!("only #{fetching} steps that fetch were found") if fetching < 9

# Runs one step with stand-ins for the tools; `works_on` is the attempt that succeeds. Returns [passed, attempts, output].
# The tool does `first` in every attempt and `more` in those that work; `also` are stand-ins that are not counted.
def attempts(file, job, name, tool, works_on, env: {}, each: 1, first: "", more: "", also: {})
  step = WORKFLOWS.fetch(file).fetch(job)["steps"].find { |item| item["name"] == name } || fail!("#{file}: no step #{name}")
  Dir.mktmpdir("retries-") do |dir|
    bin, calls = File.join(dir, "bin"), File.join(dir, "calls")
    FileUtils.mkdir_p(bin)
    File.write(calls, "")
    { tool => "echo \"$*\" >> #{calls}\n#{first}\n[ \"$(wc -l < #{calls})\" -gt #{(works_on - 1) * each} ] || exit 1\n#{more}", "sleep" => "" }.merge(also).each do |name_, body|
      File.write(File.join(bin, name_), "#!/usr/bin/env bash\n#{body}\n")
      File.chmod(0o755, File.join(bin, name_))
    end
    full = { "PATH" => "#{bin}:#{ENV.fetch('PATH')}", "RUNNER_TEMP" => dir, "GITHUB_OUTPUT" => File.join(dir, "output"), "ANSIBLE_HOME" => dir, "GITHUB_SHA" => "a" * 40 }.merge(env)
    out, err, status = Open3.capture3(full, "bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", step["run"], chdir: dir)
    [status.success?, File.readlines(calls).size, out + err]
  end
end

[["reusable-gate-vuln.yml", "vuln", "Install govulncheck", "go", {}],
 ["reusable-ansible.yml", "sanity", "Install pinned collections", "ansible-galaxy", { "COLLECTION" => "." }],
 ["reusable-gate-unit.yml", "unit", "Install the pinned collections", "ansible-galaxy", { "FOLDER" => "." }],
 ["reusable-gate-integration.yml", "integration", "Install the pinned collections", "ansible-galaxy", { "FOLDER" => "." }],
 ["reusable-gate-integration.yml", "integration", "Install the pinned collections for the scenarios", "ansible-galaxy", { "FOLDER" => "." }]].each do |file, job, name, tool, env|
  { 1 => [true, 1], 2 => [true, 2], 3 => [true, 3], 4 => [false, 3] }.each do |works_on, (good, tries)|
    ok, tried, out = attempts(file, job, name, tool, works_on, env: env)
    fail!("#{file}: #{name}: works on attempt #{works_on}: #{ok}, #{tried} tries: #{out}") unless ok == good && tried == tries
    fail!("#{file}: #{name}: three failures have to be told: #{out}") unless good || out.include?("::error::")
  end
end

# The controller is installed in two calls, and an attempt whose first one fails makes no second.
{ "reusable-changes.yml" => "plan", "reusable-release.yml" => "lint", "reusable-rules.yml" => "rules" }.each do |file, job|
  { 1 => [true, 2], 2 => [true, 3], 3 => [true, 4], 4 => [false, 3] }.each do |works_on, (good, calls)|
    ok, made, out = attempts(file, job, "Install the controller from its GitHub manifest", "ansible-galaxy", works_on)
    fail!("#{file}: the controller works on attempt #{works_on}: #{ok}, #{made} calls: #{out}") unless ok == good && made == calls && (good || out.include?("::error::"))
  end
end

# An image is built once more, and a build that fails for a reason of its own still fails.
built = "while (($#)); do [[ \"$1\" == --metadata-file ]] && echo '{\"one\":{\"containerimage.digest\":\"sha256:1\"}}' > \"$2\"; shift; done"
[["reusable-gate-build.yml", "build", "Build the image and load it", { "BAKE_FILE" => "b.hcl", "IMAGE" => "one" }],
 ["reusable-release-image.yml", "build", "Build the image from the caller's Bake target",
  { "BAKE_FILE" => "b.hcl", "SBOM" => "x", "BAKE_TARGET" => "one", "IMAGE" => "ghcr.io/owner/repo/one", "VERSION" => "v1.0.0", "PLATFORMS" => "linux/amd64" }]].each do |file, job, name, env|
  { 1 => [true, 1], 2 => [true, 2], 3 => [false, 2] }.each do |works_on, (good, tries)|
    ok, tried, out = attempts(file, job, name, "docker", works_on, env: env, more: built)
    fail!("#{file}: #{name}: works on attempt #{works_on}: #{ok}, #{tried} tries: #{out}") unless ok == good && tried == tries
    fail!("#{file}: #{name}: a second try has to be told: #{out}") unless tries == 1 || out.include?("::warning::The build failed and is tried once more.")
  end
end

# So is a template, and its second bake finds nothing of the first.
left = "half=\"$(ls build/one 2> /dev/null || true)\"\nmkdir -p build/one\ntouch build/one/half"
{ 1 => [true, 1], 2 => [true, 2], 3 => [false, 2] }.each do |works_on, (good, tries)|
  ok, tried, out = attempts("reusable-release-image.yml", "build", "Bake the template", "env", works_on,
                            env: { "NAME" => "one" }, first: left, more: "[ -z \"$half\" ] || exit 1", also: { "sudo" => "\"$@\"" })
  fail!("the bake works on attempt #{works_on}: #{ok}, #{tried} tries: #{out}") unless ok == good && tried == tries
  fail!("a second bake has to be told: #{out}") unless tries == 1 || out.include?("::warning::The bake failed and is tried once more.")
end

puts "retries: ok"
