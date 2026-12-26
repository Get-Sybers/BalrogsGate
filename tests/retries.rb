# What a workflow fetches is fetched again when a connection drops: GitHub, Go's proxy, Ansible Galaxy and the
# registries each fail for a moment now and then, and no check may turn red for that.
require "fileutils"
require "open3"
require "tmpdir"
require "yaml"

ROOT = File.expand_path("..", __dir__)
def fail!(message) = raise(message)
WORKFLOWS = Dir[File.join(ROOT, ".github/workflows/*.yml")].to_h { |file| [File.basename(file), YAML.safe_load_file(file)["jobs"]] }

# pip and actions/checkout try again by themselves, and tests/hierarchy.rb holds each curl to it.
FETCHES = /^\s*(?:if |\()*(?:cd \S+ && )?(?:[A-Z]+=\S+ )*(?:go install|go mod download|(?:\S*\/)?ansible-galaxy (?:collection|role) install|docker buildx bake(?!.*--print)) /
AGAIN = /for (?:attempt|pause) in |is tried once more/
# What no job of BalrogsGate's own CI runs is held to it once one does: ci.yml lists it under `not-run`. The
# controller of the Ansible planner is such a case, because reusable-rules.yml has the same step.
NOT_RUN = WORKFLOWS["ci.yml"].dig("changes", "with", "not-run").lines.map { |line| File.basename(line.split.first) }.freeze
CONTROLLER = "Install the controller from its GitHub manifest"
fail!("nothing is left out any more: hold every workflow to it") if NOT_RUN.empty?
fetching = 0
WORKFLOWS.except(*NOT_RUN).each do |file, jobs|
  jobs.each do |id, job|
    Array(job["steps"]).each do |step|
      script = step["run"].to_s.gsub("\\\n", " ").lines.grep_v(/^\s*(?:#|echo )/).join
      next unless script.match?(FETCHES) && step["name"] != CONTROLLER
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
def attempts(file, job, name, tool, works_on, env: {}, each: 1, more: "")
  step = WORKFLOWS.fetch(file).fetch(job)["steps"].find { |item| item["name"] == name } || fail!("#{file}: no step #{name}")
  Dir.mktmpdir("retries-") do |dir|
    bin, calls = File.join(dir, "bin"), File.join(dir, "calls")
    FileUtils.mkdir_p([bin, File.join(dir, ".github")])
    File.write(calls, "")
    File.write(File.join(dir, ".github/.pre-commit-config.yaml"), "repos:\n  - repo: https://github.com/golangci/golangci-lint\n    rev: v2.16.0\n")
    { tool => "echo \"$*\" >> #{calls}\n[ \"$(wc -l < #{calls})\" -gt #{(works_on - 1) * each} ] || exit 1\n#{more}", "sleep" => "" }.each do |name_, body|
      File.write(File.join(bin, name_), "#!/usr/bin/env bash\n#{body}\n")
      File.chmod(0o755, File.join(bin, name_))
    end
    full = { "PATH" => "#{bin}:#{ENV.fetch('PATH')}", "RUNNER_TEMP" => dir, "GITHUB_OUTPUT" => File.join(dir, "output"), "ANSIBLE_HOME" => dir, "GITHUB_SHA" => "a" * 40 }.merge(env)
    out, err, status = Open3.capture3(full, "bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", step["run"], chdir: dir)
    [status.success?, File.readlines(calls).size, out + err]
  end
end

[["reusable-go.yml", "lint", "Install golangci-lint at the .pre-commit-config.yaml pin", "go", {}],
 ["reusable-go.yml", "vuln", "Install govulncheck", "go", {}],
 ["reusable-lint.yml", "comments", "Install scc", "go", { "SCC_VERSION" => "3.7.0" }],
 ["reusable-ansible.yml", "molecule", "Install pinned collections", "ansible-galaxy", { "COLLECTION" => "." }]].each do |file, job, name, tool, env|
  { 1 => [true, 1], 2 => [true, 2], 3 => [true, 3], 4 => [false, 3] }.each do |works_on, (good, tries)|
    ok, tried, out = attempts(file, job, name, tool, works_on, env: env)
    fail!("#{file}: #{name}: works on attempt #{works_on}: #{ok}, #{tried} tries: #{out}") unless ok == good && tried == tries
    fail!("#{file}: #{name}: three failures have to be told: #{out}") unless good || out.include?("::error::")
  end
end

# An image is built once more, and a build that fails for a reason of its own still fails.
built = "while (($#)); do [[ \"$1\" == --metadata-file ]] && echo '{\"one\":{\"containerimage.digest\":\"sha256:1\"}}' > \"$2\"; shift; done"
[["reusable-container.yml", "scan", "Build the image and load it", { "BAKE_FILE" => "b.hcl", "IMAGE" => "one" }],
 ["reusable-release-image.yml", "candidate", WORKFLOWS["reusable-release-image.yml"]["candidate"]["steps"].find { |step| step["run"].to_s.include?("ci-candidate-") }["name"],
  { "BAKE_FILE" => "b.hcl", "BAKE_TARGET" => "one", "IMAGE" => "ghcr.io/owner/repo/one", "PLATFORMS" => "linux/amd64", "GITHUB_RUN_ID" => "1", "GITHUB_RUN_ATTEMPT" => "1" }]].each do |file, job, name, env|
  { 1 => [true, 1], 2 => [true, 2], 3 => [false, 2] }.each do |works_on, (good, tries)|
    ok, tried, out = attempts(file, job, name, "docker", works_on, env: env, more: built)
    fail!("#{file}: #{name}: works on attempt #{works_on}: #{ok}, #{tried} tries: #{out}") unless ok == good && tried == tries
    fail!("#{file}: #{name}: a second try has to be told: #{out}") unless tries == 1 || out.include?("::warning::The build failed and is tried once more.")
  end
end

puts "retries: ok"
