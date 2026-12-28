require "json"
require "open3"
require "tmpdir"
require "yaml"

root = File.expand_path("..", __dir__)
# reusable-ansible.yml lints and then calls the test gate, which stands by itself behind reusable-gate-lint.yml. They are read as one.
workflow, gate = %w[reusable-ansible.yml reusable-gate-test-ansible.yml].map { |file| YAML.safe_load_file(File.join(root, ".github/workflows", file)) }
handed = (gate["on"] || gate[true]).dig("workflow_call", "inputs").keys
raise "the older one has to call the gate with every input, and with tox off as well" unless workflow.dig("jobs", "test") ==
  { "needs" => %w[collection sanity], "if" => "${{ !failure() && !cancelled() }}", "uses" => "./.github/workflows/reusable-gate-test-ansible.yml",
    "permissions" => { "contents" => "read" }, "with" => handed.to_h { |name| [name, "${{ inputs.#{name} }}"] } }
jobs = workflow.fetch("jobs").except("test").merge(gate.fetch("jobs"))
collection, environments = jobs.fetch("collection"), jobs.fetch("environments")
finds = { "sanity" => ["collection", collection], "unit" => ["environments", environments], "integration" => ["environments", environments] }
shaped = ->(job) { job.fetch("steps").find { |item| item["id"] == "matrices" } or raise "missing the step that shapes the matrices" }

{
  "sanity" => "sanity",
  "unit" => "unit",
  "integration" => "integration"
}.each do |job_name, scope|
  step_id = "#{scope}-matrix"
  finder, from = finds.fetch(scope)
  output = from.fetch("outputs").fetch("#{scope}-envs")
  raise "#{scope}: output must come from the shaped tox matrix" unless output == "${{ steps.matrices.outputs.#{scope} }}"

  step = from.fetch("steps").find { |item| item["id"] == step_id }
  raise "#{scope}: missing tox-ansible matrix generation step" unless step
  raise "#{scope}: matrix must use caller tox configuration" unless step["run"].include?("--conf tox-ansible.ini --gh-matrix --matrix-scope #{scope}")
  raise "#{scope}: the shaping step must read the tox matrix" unless shaped.call(from).dig("env", scope.upcase) == "${{ steps.#{step_id}.outputs.envlist }}"

  job = jobs.fetch(job_name)
  raise "#{job_name}: must run every generated tox environment" unless
    job.dig("strategy", "matrix") == { "include" => "${{ fromJSON(needs.#{finder}.outputs.#{scope}-envs) }}" }
  python = job.fetch("steps").find { |item| item["uses"].to_s.start_with?("actions/setup-python@") }
  versions = python.fetch("with").fetch("python-version").lines.map(&:strip)
  raise "#{job_name}: install matrix Python before activating toolchain Python" unless
    versions == ['${{ matrix.python }}', '${{ inputs.python }}']
  run = job.fetch("steps").find { |item| item["run"] == 'tox --ansible -e "$TOX_ENV" --conf tox-ansible.ini' }
  raise "#{job_name}: must execute the matrix environment" unless run && run.dig("env", "TOX_ENV") == "${{ matrix.env }}"
end

raise "integration: must wait for the unit tests" unless jobs.fetch("integration").fetch("needs").sort == %w[environments unit]
# Integration is skipped only when the caller switched it off: an empty matrix fails in `environments`.
raise "integration: only the caller's input may skip it" unless jobs.dig("integration", "if") == "inputs.integration"
raise "environments: the shaping step must know whether integration was asked for" unless shaped.call(environments).dig("env", "WANT_INTEGRATION") == "${{ inputs.integration }}"

# The matrices as tox-ansible writes them, shaped into one name and one Python to an entry.
def tox(*names) = JSON.generate(names.map { |name| { "description" => name, "factors" => name.split("-"), "name" => name, "python" => name[/py(\d\.\d+)/, 1] } })

def matrices(job, **given)
  Dir.mktmpdir("ansible-matrices-") do |dir|
    output = File.join(dir, "output")
    env = { "WANT_INTEGRATION" => "false", "INTEGRATION" => "", "GITHUB_OUTPUT" => output }.merge(given.transform_keys { |key| key == :want ? "WANT_INTEGRATION" : key.to_s.upcase })
    out, err, status = Open3.capture3(env, "bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", job.fetch("steps").find { |item| item["id"] == "matrices" }.fetch("run"))
    written = File.exist?(output) ? File.read(output).lines.to_h { |line| line.chomp.split("=", 2) } : {}
    [status.success?, written.transform_values { |value| JSON.parse(value) }, out + err]
  end
end

sanity = tox("sanity-py3.13-2.21", "sanity-py3.12-2.19")
unit = tox("unit-py3.13-2.21")
ok, written, out = matrices(collection, sanity: sanity)
raise "the sanity matrix was not shaped:\n#{out}" unless ok && written == { "sanity" => [{ "env" => "sanity-py3.13-2.21", "python" => "3.13" }, { "env" => "sanity-py3.12-2.19", "python" => "3.12" }] }
ok, written, out = matrices(environments, unit: unit)
raise "the unit matrix was not shaped:\n#{out}" unless ok && written == { "unit" => [{ "env" => "unit-py3.13-2.21", "python" => "3.13" }], "integration" => [] }
ok, written, out = matrices(environments, unit: unit, integration: tox("integration-py3.13-2.21"), want: "true")
raise "the integration matrix was not shaped:\n#{out}" unless ok && written["integration"] == [{ "env" => "integration-py3.13-2.21", "python" => "3.13" }]
# Asked for and not there: a failure, never a skipped job.
["[]", ""].each do |empty|
  ok, written, out = matrices(environments, unit: unit, integration: empty, want: "true")
  raise "integration was asked for, found nothing and passed" if ok || !written.empty?
  raise "the missing integration tests must be named:\n#{out}" unless
    out.include?("::error::tox-ansible found no integration environment. integration is on: add tests under tests/integration, or call with integration: false.")
end
{ "sanity" => [collection, { sanity: "[]" }], "unit" => [environments, { unit: "" }] }.each do |scope, (job, given)|
  ok, written, out = matrices(job, **given)
  raise "an empty #{scope} matrix passed" if ok || !written.empty?
  raise "the empty #{scope} matrix must be named:\n#{out}" unless out.include?("::error::tox-ansible found no #{scope} environment.")
end
ok, = matrices(collection, sanity: JSON.generate([{ "name" => "sanity", "python" => 3.13 }]))
raise "a matrix entry without a name and a Python as text passed" if ok

install = collection.fetch("steps").find { |step| step["name"] == "Install toolchain" }
script = install.fetch("run")
raise "ansible-lint must come from the caller pre-commit pin" unless
  script.include?('select(.repo == "https://github.com/ansible/ansible-lint")') &&
  script.include?('ansible-lint==${rev#v}') &&
  script.include?("must pin ansible-lint")
raise "ansible-lint version must not be a workflow input" if (workflow["on"] || workflow[true]).dig("workflow_call", "inputs")&.key?("ansible-lint")

# A collection that is not the whole repository, and one without every part of the standard layout.
inputs = (workflow["on"] || workflow[true]).dig("workflow_call", "inputs")
raise "the collection must be the repository's root unless the caller says otherwise" unless inputs.dig("collection", "default") == "."
%w[pins changelog tox].each { |part| raise "#{part} must be on by default" unless inputs.dig(part, "type") == "boolean" && inputs.dig(part, "default") == true }
in_collection = lambda do |job, name|
  found = jobs.fetch(job).fetch("steps").find { |item| item["name"] == name } or raise "#{job}: no step #{name}"
  raise "#{job}: #{name} must run in the collection's directory" unless found["working-directory"] == "${{ inputs.collection }}"
  found
end
{ "Pin discipline" => "inputs.pins", "Changelog fragments" => "inputs.changelog", "Build artifact" => nil,
  "Generate supported sanity environments" => "inputs.tox" }.each do |name, condition|
  raise "collection: #{name}: only the caller's input may leave it out" unless in_collection.call("collection", name)["if"] == condition
end
{ "unit" => "inputs.tox", "integration" => "inputs.integration" }.each do |scope, condition|
  raise "environments: only the caller's input may leave out #{scope}" unless in_collection.call("environments", "Generate supported #{scope} environments")["if"] == condition
end
in_collection.call("sanity", "Run tox-ansible sanity environment")
in_collection.call("unit", "Run tox-ansible unit environment")
in_collection.call("integration", "Run tox-ansible integration environment")
in_collection.call("molecule", "Every Molecule scenario")
%w[sanity unit].each { |job| raise "#{job}: only the caller's input may skip it" unless jobs.dig(job, "if") == "inputs.tox" }
# Without tox the unit job is skipped, and a job that waits for a skipped one is skipped with it unless it says otherwise.
raise "molecule: must run whenever it was asked for and nothing before it failed" unless
  jobs.dig("molecule", "if") == "${{ !failure() && !cancelled() && inputs.molecule }}" && jobs.dig("molecule", "needs") == %w[environments unit]

def step_run(body, env: {}, files: {}, tools: {})
  Dir.mktmpdir("ansible-gate-") do |dir|
    repo, bin, calls = File.join(dir, "repo"), File.join(dir, "bin"), File.join(dir, "calls")
    Dir.mkdir(repo)
    Dir.mkdir(bin)
    File.write(calls, "")
    files.each do |path, text|
      system("mkdir", "-p", File.join(repo, File.dirname(path)), exception: true)
      File.write(File.join(repo, path), text)
    end
    tools.each do |tool, text|
      File.write(File.join(bin, tool), "#!/usr/bin/env bash\nprintf '%s\\n' \"#{tool} $*\" >> #{calls}\n#{text}\n")
      File.chmod(0o755, File.join(bin, tool))
    end
    out, err, status = Open3.capture3({ "PATH" => "#{bin}:#{ENV.fetch('PATH')}" }.merge(env), "bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", body, chdir: repo)
    [status.success?, File.read(calls).lines.map(&:chomp), out + err]
  end
end
body = ->(name, job = collection) { job.fetch("steps").find { |item| item["name"] == name }.fetch("run") }

# What is switched off is written in the caller, and nothing that is there can be switched off.
on = { "COLLECTION" => "a/b", "PINS" => "true", "CHANGELOG" => "true", "TOX" => "true", "INTEGRATION" => "false" }
off = on.merge("PINS" => "false", "CHANGELOG" => "false", "TOX" => "false")
agree = ->(env, files, job = collection) { step_run(body.call("The inputs agree", job), env: env, files: files) }
bare = { "a/b/galaxy.yml" => "x\n" }
full = bare.merge("a/b/scripts/check_pins.py" => "", "a/b/changelogs/config.yaml" => "", "a/b/tox-ansible.ini" => "")
{ "the standard layout" => [on, full], "a collection without its parts" => [off, bare], "a part that is missing and on fails in its own step" => [on, bare] }.each do |what, (env, files)|
  ok, _, out = agree.call(env, files)
  raise "inputs: #{what} was refused: #{out}" unless ok
end
{ "a directory without a collection" => [on, {}, "holds no galaxy.yml"], "pins that are there and off" => [off, bare.merge("a/b/scripts/check_pins.py" => ""), "pins is off, and the collection has scripts/check_pins.py"],
  "fragments that are there and off" => [off, bare.merge("a/b/changelogs/config.yaml" => ""), "changelog is off"], "tests that are there and off" => [off, bare.merge("a/b/tox-ansible.ini" => ""), "tox is off"],
  "integration without tox" => [off.merge("INTEGRATION" => "true"), bare, "integration is on and tox is off"] }.each do |what, (env, files, message)|
  ok, _, out = agree.call(env, files)
  raise "inputs: #{what} was accepted" if ok || !out.include?("::error::") || !out.include?(message)
  # The gate asks the same of what it takes itself. Pins and fragments are the linter's.
  passed, _, said = agree.call(env, files, environments)
  mine = !message.match?(/pins|changelog/)
  raise "inputs of the gate: #{what}: #{said}" if passed == mine || (mine && !said.include?(message))
end

pin = { ".github/.pre-commit-config.yaml" => "repos:\n  - repo: https://github.com/ansible/ansible-lint\n    rev: v26.11.1\n" }
{ "2.21.5" => 'python3 -m pip install -r ci/lock.txt ansible-core==2.21.5 ansible-lint==26.11.1', "" => 'python3 -m pip install -r ci/lock.txt ansible-lint==26.11.1' }.each do |core, call|
  ok, calls, out = step_run(body.call("Install toolchain"), env: { "CORE" => core, "REQUIREMENTS" => "ci/lock.txt", "CRYPTOGRAPHY_BELOW" => "51", "RUNNER_TEMP" => ".", "GITHUB_ENV" => "env" },
                                                            files: pin.merge("ci/lock.txt" => "tox==1\n"), tools: { "python3" => "" })
  raise "toolchain with ansible-core #{core.inspect}: #{calls}\n#{out}" unless ok && calls == [call]
end
{ {} => "ansible-lint --profile production", { ".github/.ansible-lint" => "" } => "ansible-lint --profile production -c .github/.ansible-lint" }.each do |files, call|
  ok, calls, = step_run(body.call("ansible-lint (production profile)"), files: files, tools: { "ansible-lint" => "" })
  raise "ansible-lint: #{calls}" unless ok && calls == [call]
end
[1, 3].each do |works_on|
  ok, calls, = step_run(body.call("Install pinned collections"), env: { "COLLECTION" => "a/b" }, tools: { "ansible-galaxy" => "[[ $(grep -c '^ansible-galaxy' #{'"$(dirname "$0")/../calls"'}) -ge #{works_on} ]]", "sleep" => "" })
  raise "collections: attempt #{works_on}: #{calls}" unless ok && calls.grep(/^ansible-galaxy/) == ["ansible-galaxy collection install --offline -r a/b/requirements.yml"] * works_on
end
ok, calls, out = step_run(body.call("Install pinned collections"), env: { "COLLECTION" => "." }, tools: { "ansible-galaxy" => "exit 1", "sleep" => "" })
raise "collections: three failures passed: #{calls}" if ok || calls.grep(/^ansible-galaxy/).size != 3 || !out.include?("in three attempts")
# Where they are given to an environment, only what is in it counts as installed: a collection of the same repository is in sight.
given = jobs.values.flat_map { |job| job["steps"] || [] }.select { |step| step["run"].to_s.include?('-p "$RUNNER_TEMP/collections"') }
raise "an environment lacks what the repository holds" unless given.size == 3 && given.all? { |step| step.dig("env", "ANSIBLE_COLLECTIONS_PATH") == "${{ runner.temp }}/collections" }

puts "ansible workflow: ok"
