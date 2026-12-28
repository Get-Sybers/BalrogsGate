# Images in the stages: Build finds every image of a Bake definition, builds it and keeps it, Vuln searches it, and Integration
# tries it with the caller's own script. reusable-container.yml lints the Dockerfiles and then calls the three.
# The steps are run here against a stand-in `docker` that answers as Bake does.
require "fileutils"
require "json"
require "open3"
require "tmpdir"
require "yaml"

ROOT = File.expand_path("../..", __dir__)
OLDER = File.join(ROOT, ".github/workflows/reusable-container.yml")
STAGES = %w[build vuln integration].to_h { |stage| [stage, File.join(ROOT, ".github/workflows/reusable-gate-#{stage}.yml")] }.freeze
WORKFLOW = YAML.safe_load_file(OLDER)
GATES = STAGES.transform_values { |file| YAML.safe_load_file(file) }.freeze
TEXT = [OLDER, *STAGES.values].map { |file| File.read(file) }.join
JOBS = WORKFLOW.fetch("jobs").slice("images", "hadolint").merge(GATES.transform_values { |gate| gate["jobs"].values.last }).freeze
INPUTS = (WORKFLOW["on"] || WORKFLOW[true]).dig("workflow_call", "inputs")

def fail!(message) = raise(message)
def script(job, name) = JOBS.fetch(job).fetch("steps").find { |step| step["name"] == name }&.fetch("run") || fail!("#{job}: no step #{name}")

# Shape: the gate only reads. Publishing is another workflow, so a caller grants no write to check a pull request.
fail!("no workflow may hold a permission by default") unless [WORKFLOW, *GATES.values].all? { |flow| flow["permissions"] == { "contents" => "none" } }
{ "build" => ["hadolint", %w[bake-file bake-target version-arg]], "vuln" => ["build", %w[bake-file bake-target]], "integration" => ["vuln", %w[bake-file bake-target test-script]] }.each do |stage, (before, names)|
  fail!("the older one has to call #{stage} for its images: #{WORKFLOW.dig('jobs', stage)}") unless WORKFLOW.dig("jobs", stage) ==
    { "name" => stage.capitalize, "needs" => [before], "uses" => "./.github/workflows/reusable-gate-#{stage}.yml", "permissions" => { "contents" => "read" },
      "with" => { "technology" => "Container" }.merge(names.to_h { |name| [name, "${{ inputs.#{name} }}"] }) }
end
JOBS.each { |id, job| fail!("#{id}: must only read contents") unless job["permissions"] == { "contents" => "read" } }
fail!("the gate must not reach a registry") if TEXT.match?(%r{docker/login-action|--push|type=registry|ghcr\.io})
fail!("a Bake target must be required") unless INPUTS.dig("bake-target", "required") == true
template = YAML.safe_load_file(File.join(ROOT, "templates/ci-container.yml"))
fail!("the template's image job must ask for its Bake target") unless template.dig("jobs", "image", "with", "bake-target") == "REPLACE_WITH_BAKE_TARGET"
fail!("the template's CI may publish nothing: a release is a workflow of its own, which asks the owner") if File.read(File.join(ROOT, "templates/ci-container.yml")).match?(%r{workflows/reusable-release|: write})
fail!("the template's gate must hold no write permission") unless template.dig("jobs", "image", "permissions") == { "contents" => "read" }
JOBS.each { |id, job| job.fetch("steps").each { |step| fail!("#{id}: an input must reach a script through env") if step["run"].to_s.match?(/\$\{\{\s*inputs/) } }
build = script("build", "Build the image and load it")
fail!("Build must build the caller's target for one platform and keep it local") unless
  ['--set "$IMAGE.platform=linux/amd64"', '--set "$IMAGE.output=type=docker"', "--load"].all? { |part| build.include?(part) }
fail!("Vuln must judge what Build has made") unless script("vuln", "Search the image (CRITICAL, HIGH; fixed only)").end_with?('"ci-scan:$GITHUB_SHA"') && build.include?("ci-scan:$GITHUB_SHA")
# The image goes from stage to stage as a file, by one name, and a run that is started again puts its own in the place of the last.
image = ->(job, name) { JOBS.fetch(job)["steps"].find { |step| step["name"] == name } || fail!("#{job}: no step #{name}") }
kept = image.call("build", "Keep it for the stages behind this one")["with"]
fail!("Build keeps the image: #{kept}") unless kept.slice("name", "path", "overwrite", "if-no-files-found") == { "name" => "${{ matrix.artifact }}", "path" => "${{ runner.temp }}/${{ matrix.artifact }}", "overwrite" => true, "if-no-files-found" => "error" } &&
  script("build", "Write the image to a file") == 'docker save "ci-scan:$GITHUB_SHA" | gzip -1 > "$RUNNER_TEMP/$ARTIFACT"'
%w[vuln integration].each do |stage|
  taken = image.call(stage, "Take the image that Build has made")["with"]
  fail!("#{stage} takes the image: #{taken}") unless taken == { "name" => kept["name"], "path" => "${{ runner.temp }}" } && script(stage, "Load it") == 'docker load --input "$RUNNER_TEMP/$ARTIFACT"'
end

# What Bake prints (buildx 0.39) for a file with the groups `default` and `more` and the targets `one` and `two`,
# where `two` is built from `one`.
ONE = { "context" => ".", "dockerfile" => "one/Dockerfile" }.freeze
TWO = { "context" => "two", "contexts" => { "base" => "target:one" }, "dockerfile" => "Dockerfile" }.freeze
LINKED = ONE.merge("output" => [{ "type" => "cacheonly" }]).freeze
PRINTED = {
  "default" => { "group" => { "default" => { "targets" => %w[more one] }, "more" => { "targets" => %w[two] } }, "target" => { "one" => ONE, "two" => TWO } },
  "more" => { "group" => { "default" => { "targets" => %w[more] }, "more" => { "targets" => %w[two] } }, "target" => { "one" => LINKED, "two" => TWO } },
  "one" => { "group" => { "default" => { "targets" => %w[one] } }, "target" => { "one" => ONE } },
  "two" => { "group" => { "default" => { "targets" => %w[two] } }, "target" => { "one" => LINKED, "two" => TWO } },
  # A target that is itself called default, in a file without a group of that name.
  "plain" => { "group" => { "default" => { "targets" => %w[default] } }, "target" => { "default" => { "context" => "." } } }
}.freeze

def run_step(body, files, env: {}, tools: {})
  Dir.mktmpdir("container-gate-") do |dir|
    repo, bin, output = File.join(dir, "repo"), File.join(dir, "bin"), File.join(dir, "output")
    FileUtils.mkdir_p([repo, bin])
    File.write(output, "")
    files.each do |path, text|
      FileUtils.mkdir_p(File.join(repo, File.dirname(path)))
      File.write(File.join(repo, path), text)
    end
    tools.each do |name, text|
      File.write(File.join(bin, name), "#!/usr/bin/env bash\n#{text}\n")
      File.chmod(0o755, File.join(bin, name))
    end
    system("git", "init", "-q", repo, exception: true)
    system("git", "-C", repo, "add", "-A", exception: true)
    full = { "PATH" => "#{bin}:#{ENV.fetch('PATH')}", "GITHUB_OUTPUT" => output, "GITHUB_STEP_SUMMARY" => File::NULL, "RUNNER_TEMP" => dir }.merge(env)
    out, err, status = Open3.capture3(full, "bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", body, chdir: repo)
    [status.success?, File.read(output).lines.to_h { |line| line.chomp.split("=", 2) }, out + err]
  end
end

# The same cases for the two that find the images: Build, and the older workflow for its hadolint.
BUILD_FIND = GATES["build"].dig("jobs", "find", "steps").find { |step| step["id"] == "images" }["run"]
FINDS = { "Build" => BUILD_FIND, "the older one" => script("images", "Every image of the Bake definition") }.freeze
FILES = { "one/Dockerfile" => "FROM scratch\nARG V=v1.2.3\n", "two/Dockerfile" => "ARG V=v0.1.0\nFROM scratch\nARG V\n", "Dockerfile" => "FROM scratch\n" }.freeze
def find(name, files: FILES, version_arg: "", printed: PRINTED[name], target: name)
  docker = "if [[ \"$*\" != 'buildx bake --file docker-bake.hcl --print #{target}' ]]; then echo \"unexpected: $*\" >&2; exit 9; fi\ncat <<'JSON'\n#{JSON.generate(printed)}\nJSON"
  answers = FINDS.map do |who, body|
    ok, written, out = run_step(body, files, env: { "TECHNOLOGY" => "", "BAKE_FILE" => "docker-bake.hcl", "BAKE_TARGET" => target, "VERSION_ARG" => version_arg }, tools: { "docker" => docker })
    written = JSON.parse(written["images"]).then { |images| { "names" => JSON.generate(images.map { |image| image["name"] }), "dockerfiles" => JSON.generate(images.map { |image| image["dockerfile"] }.uniq.sort) } } if written["images"]
    [who, [ok, written["names"] && JSON.parse(written["names"]), written["dockerfiles"] && JSON.parse(written["dockerfiles"]), out.lines.grep_v(/jq: error/).join]]
  end.to_h
  fail!("the two find the images in different ways: #{answers}") unless answers.values.uniq.size == 1
  answers.values.first
end

{ "default" => [%w[one two], %w[one/Dockerfile two/Dockerfile]], "more" => [%w[two], %w[two/Dockerfile]],
  "one" => [%w[one], %w[one/Dockerfile]], "two" => [%w[two], %w[two/Dockerfile]] }.each do |name, expected|
  ok, names, dockerfiles, out = find(name)
  fail!("find: #{name}: #{[names, dockerfiles]}\n#{out}") unless ok && [names, dockerfiles] == expected
end
ok, names, dockerfiles, out = find("plain", target: "default")
fail!("find: a target called default: #{names}\n#{out}") unless ok && names == %w[default] && dockerfiles == %w[Dockerfile]
ok, names, _, out = find("default", printed: { "group" => { "default" => { "targets" => [] } }, "target" => {} })
fail!("find: a group without a target passed: #{names}\n#{out}") if ok
ok, names, _, out = find("default", files: FILES.reject { |path, _| path == "two/Dockerfile" })
fail!("find: a Dockerfile that is not there passed") if ok || names
fail!("find: the image must be named: #{out}") unless out.include?("::error::The Dockerfile of the image two is not in this repository.")
# Versions: every image has to carry one, and the first definition in the file counts.
ok, names, _, out = find("default", version_arg: "V")
fail!("find: versions were rejected: #{out}") unless ok && names == %w[one two] && out.include?("one: one/Dockerfile v1.2.3") && out.include?("two: two/Dockerfile v0.1.0")
{ "none" => "FROM scratch\n", "an empty one" => "ARG V=\"\"\n", "no v" => "ARG V=1.2.3\n", "two parts" => "ARG V=v1.2\n", "a suffix" => "ARG V=v1.2.3-rc1\n", "another argument" => "ARG VX=v1.2.3\n" }.each do |what, text|
  ok, names, _, out = find("default", files: FILES.merge("two/Dockerfile" => text), version_arg: "V")
  fail!("find: an image with #{what} passed") if ok || names
  fail!("find: #{what}: the image must be named: #{out}") unless out.include?("::error::The Dockerfile of the image two has to hold its version as 'ARG V=vX.Y.Z'.")
end
# A Dockerfile that holds a version and is no image of the group would be built by no run.
forgotten = FILES.merge("three/Dockerfile" => "ARG V=v0.1.0\nFROM scratch\n")
ok, names, _, out = find("default", files: forgotten, version_arg: "V")
fail!("find: an image the group does not name passed") if ok || names
fail!("find: the forgotten Dockerfile must be named: #{out}") unless out.include?("::error::A Dockerfile holds V and is no image of the group default.") && out.include?("It is this file: three/Dockerfile")
[%(ARG V="v0.1.0"\n), "ARG V=nightly\n"].each do |text|
  ok, = find("default", files: FILES.merge("three/Dockerfile" => "#{text}FROM scratch\n"), version_arg: "V")
  fail!("find: a forgotten image with #{text.inspect} passed") if ok
end
# An empty default holds no version: a test's stand-in is no image of the repository.
['""', "''", ""].each do |empty|
  ok, names, _, out = find("default", files: FILES.merge("tests/standin/Dockerfile" => "ARG V=#{empty}\nFROM scratch\n"), version_arg: "V")
  fail!("find: a stand-in with #{empty.inspect} was held for an image: #{out}") unless ok && names == %w[one two]
end
ok, _, _, out = find("default", files: FILES.merge("ci/tool.Dockerfile" => "FROM scratch\n", "notes.txt" => "ARG V=v0.1.0\n"), version_arg: "V")
fail!("find: a Dockerfile without a version is no image, and other files are none either: #{out}") unless ok
ok, names, _, out = find("one", version_arg: "V")
fail!("find: a single target asks nothing of the others: #{out}") unless ok && names == %w[one]
ok, = find("default", version_arg: "V;id")
fail!("find: a malformed argument name passed") if ok

# Every image is tested once it is built, by the caller's own script, and one without a script is told so or refused.
fail!("the test must get what was built") unless image.call("integration", "Test the image")["env"] ==
  { "IMAGE" => "ci-scan:${{ github.sha }}", "NAME" => "${{ matrix.image }}", "SCRIPT" => "${{ inputs.test-script }}" }
tried = ->(given, files) { run_step(script("integration", "Test the image"), files, env: { "IMAGE" => "ci-scan:abc", "NAME" => "one", "SCRIPT" => given }) }
works = { "one/test/contract_test.sh" => "echo \"tested $IMAGE\"\n", "two/test/contract_test.sh" => "echo wrong\n" }
ok, _, out = tried.call("{image}/test/contract_test.sh", works)
fail!("test: the image's own script must run on what was built: #{out}") unless ok && out == "tested ci-scan:abc\n"
ok, _, out = tried.call("test.sh", { "test.sh" => "[[ $NAME == one ]] && echo \"one script for all: $NAME\"\n" })
fail!("test: one script may test every image: #{out}") unless ok && out.include?("one script for all: one")
ok, _, out = tried.call("{image}/test/contract_test.sh", { "one/test/contract_test.sh" => "echo broken; exit 3\n" })
fail!("test: an image that fails its test passed: #{out}") if ok
{ "{image}/test/contract_test.sh" => {}, "/etc/profile" => works, "../{image}.sh" => works, "{image}/test" => works }.each do |given, files|
  ok, _, out = tried.call(given, files)
  fail!("test: #{given} was taken for a test: #{out}") if ok || !out.include?("::error title=No test::one has no test")
end
ok, _, out = tried.call("", works)
fail!("test: a caller without a test must be told: #{out}") unless ok && out.include?("::warning title=Not tested::one is built and scanned")

# hadolint runs over every Dockerfile, with .github/.hadolint.yaml when there is one, and one finding fails the step.
LINT = script("hadolint", "Lint the Dockerfile of every image")
lint = lambda do |files, bad = "none"|
  run_step(LINT, files, env: { "DOCKERFILES" => '["one/Dockerfile","two/Dockerfile"]' }, tools: { "hadolint" => "echo \"hadolint $*\"\n[[ \"${@: -1}\" != #{bad} ]]" })
end
ok, _, out = lint.call(FILES)
fail!("hadolint: root layout: #{out}") unless ok && out.lines.grep(/^hadolint/).map(&:chomp) == ["hadolint one/Dockerfile", "hadolint two/Dockerfile"]
ok, _, out = lint.call(FILES.merge(".github/.hadolint.yaml" => "ignored:\n"))
fail!("hadolint: .github/ layout: #{out}") unless ok && out.lines.grep(/^hadolint/).all? { |line| line.include?("--config .github/.hadolint.yaml") }
ok, _, out = lint.call(FILES, "one/Dockerfile")
fail!("hadolint: a finding in the first of two files passed") if ok
fail!("hadolint: the second file must still be linted: #{out}") unless out.include?("hadolint two/Dockerfile")

puts "container workflow: ok"
