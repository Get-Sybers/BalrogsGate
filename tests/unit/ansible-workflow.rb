# A collection in the stages: Build, Unit and Integration, and reusable-ansible.yml, which lints one and then calls the three.
require "json"
require "open3"
require "tmpdir"
require "yaml"

root = File.expand_path("../..", __dir__)
workflow = YAML.safe_load_file(File.join(root, ".github/workflows/reusable-ansible.yml"))
gates = %w[build unit integration].to_h { |stage| [stage, YAML.safe_load_file(File.join(root, ".github/workflows/reusable-gate-#{stage}.yml"))] }
# The older one hands every stage its collection, and with tox off `sanity` is skipped and takes nothing with it.
handed = { "technology" => "Ansible", "ansible-collection" => "${{ inputs.collection }}", "ansible-requirements" => "${{ inputs.requirements }}",
           "ansible-python" => "${{ inputs.python }}" }
{ "build" => [%w[collection sanity], "", {}], "unit" => [%w[build], " && inputs.tox", {}],
  "integration" => [%w[unit], " && (inputs.molecule || inputs.integration)", { "ansible-molecule" => "${{ inputs.molecule }}", "ansible-tox" => "${{ inputs.integration }}" }] }.each do |stage, (before, more, also)|
  raise "the older one has to call #{stage} for its collection: #{workflow.dig('jobs', stage)}" unless workflow.dig("jobs", stage) ==
    { "name" => stage.capitalize, "needs" => before, "if" => "${{ !failure() && !cancelled()#{more} }}", "uses" => "./.github/workflows/reusable-gate-#{stage}.yml",
      "permissions" => { "contents" => "read" }, "with" => handed.merge(also) }
end
jobs = workflow.fetch("jobs").slice("collection", "sanity").merge(gates.transform_values { |gate| gate["jobs"].values.last })
collection = jobs.fetch("collection")
named = ->(job, name) { jobs.fetch(job).fetch("steps").find { |item| item["name"] == name } or raise "#{job}: no step #{name}" }

# ---- sanity, in a matrix of the older one
raise "sanity: output must come from the shaped tox matrix" unless collection.dig("outputs", "sanity-envs") == "${{ steps.matrices.outputs.sanity }}"
raise "sanity: matrix must use caller tox configuration" unless named.call("collection", "Generate supported sanity environments")["run"].include?("--conf tox-ansible.ini --gh-matrix --matrix-scope sanity")
raise "sanity: must run every generated tox environment" unless jobs.dig("sanity", "strategy", "matrix") == { "include" => "${{ fromJSON(needs.collection.outputs.sanity-envs) }}" }
versions = ->(step) { step.dig("with", "python-version").lines.map(&:strip) }
raise "sanity: install matrix Python before activating toolchain Python" unless versions.call(named.call("sanity", "Set up Python")) == ["${{ matrix.python }}", "${{ inputs.python }}"]
raise "sanity: must execute the matrix environment" unless named.call("sanity", "Run tox-ansible sanity environment").slice("run", "env") == { "run" => 'tox --ansible -e "$TOX_ENV" --conf tox-ansible.ini', "env" => { "TOX_ENV" => "${{ matrix.env }}" } }

# ---- unit and integration: tox-ansible is asked for the environments, and all of them run, each on the Python that it needs
def run_script(body, env, dir) = Open3.capture2e(env, "bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", body, chdir: dir)
{ "unit" => "matrix.technology == 'Ansible'", "integration" => "matrix.how == 'tox'" }.each do |scope, condition|
  ask, take, pythons, run = ["Ask tox-ansible for the environments", "Take their names, and the Pythons that they need", "Set up those Pythons", "Run the #{scope} tests in each environment"].map { |name| named.call(scope, name) }
  raise "#{scope}: every step of it is for the same jobs" unless [ask, take, pythons, run].map { |step| step["if"] }.uniq == [condition]
  raise "#{scope}: tox-ansible is asked with the caller's settings" unless ask["run"] == "tox --ansible --conf tox-ansible.ini --gh-matrix --matrix-scope #{scope}" && take["env"] == { "LISTED" => "${{ steps.#{ask['id']}.outputs.envlist }}" }
  raise "#{scope}: the Python of the toolchain is the last one" unless versions.call(pythons) == ["${{ steps.#{take['id']}.outputs.pythons }}", "${{ inputs.ansible-python }}"]
  raise "#{scope}: all of them run" unless run["run"] == 'tox --ansible -e "$NAMES" --conf tox-ansible.ini' && run["env"] == { "NAMES" => "${{ steps.#{take['id']}.outputs.names }}" }
  [ask, run].each { |step| raise "#{scope}: #{step['name']} must run in the collection's directory" unless step["working-directory"] == "${{ matrix.folder }}" }
  Dir.mktmpdir("environments-") do |dir|
    listed = JSON.generate(%w[2.21 2.20].flat_map { |core| %w[3.13 3.12].map { |python| { "name" => "#{scope}-py#{python}-#{core}", "python" => python } } })
    out, status = run_script(take["run"], { "LISTED" => listed, "GITHUB_OUTPUT" => File.join(dir, "output") }, dir)
    names = %w[2.20 2.21].flat_map { |core| %w[3.12 3.13].map { |python| "#{scope}-py#{python}-#{core}" } }.sort.join(",")
    raise "#{scope}: the environments: #{out}" unless status.success? && File.read(File.join(dir, "output")) == "names=#{names}\npythons<<END\n3.12\n3.13\nEND\n"
    ["[]", "", "nonsense", '[{"name": "x", "python": 3.13}]'].each do |empty|
      out, status = run_script(take["run"], { "LISTED" => empty, "GITHUB_OUTPUT" => File::NULL }, dir)
      raise "#{scope}: none was found, and it passed: #{out}" if status.success? || !out.include?("::error::tox-ansible found no #{scope} environment.")
    end
  end
end

# The matrices as tox-ansible writes them, shaped into one name and one Python to an entry.
def tox(*names) = JSON.generate(names.map { |name| { "description" => name, "factors" => name.split("-"), "name" => name, "python" => name[/py(\d\.\d+)/, 1] } })

def matrices(job, **given)
  Dir.mktmpdir("ansible-matrices-") do |dir|
    output = File.join(dir, "output")
    env = { "GITHUB_OUTPUT" => output }.merge(given.transform_keys { |key| key.to_s.upcase })
    out, err, status = Open3.capture3(env, "bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", job.fetch("steps").find { |item| item["id"] == "matrices" }.fetch("run"))
    written = File.exist?(output) ? File.read(output).lines.to_h { |line| line.chomp.split("=", 2) } : {}
    [status.success?, written.transform_values { |value| JSON.parse(value) }, out + err]
  end
end

sanity = tox("sanity-py3.13-2.21", "sanity-py3.12-2.19")
ok, written, out = matrices(collection, sanity: sanity)
raise "the sanity matrix was not shaped:\n#{out}" unless ok && written == { "sanity" => [{ "env" => "sanity-py3.13-2.21", "python" => "3.13" }, { "env" => "sanity-py3.12-2.19", "python" => "3.12" }] }
ok, written, out = matrices(collection, sanity: "[]")
raise "an empty sanity matrix passed" if ok || !written.empty? || !out.include?("::error::tox-ansible found no sanity environment.")
ok, = matrices(collection, sanity: JSON.generate([{ "name" => "sanity", "python" => 3.13 }]))
raise "a matrix entry without a name and a Python as text passed" if ok

# A collection that is not the whole repository, and one without every part of the standard layout.
inputs = (workflow["on"] || workflow[true]).dig("workflow_call", "inputs")
raise "the collection must be the repository's root unless the caller says otherwise" unless inputs.dig("collection", "default") == "."
%w[pins changelog tox].each { |part| raise "#{part} must be on by default" unless inputs.dig(part, "type") == "boolean" && inputs.dig(part, "default") == true }
in_collection = lambda do |job, name|
  found = jobs.fetch(job).fetch("steps").find { |item| item["name"] == name } or raise "#{job}: no step #{name}"
  raise "#{job}: #{name} must run in the collection's directory" unless found["working-directory"] == "${{ inputs.collection }}"
  found
end
{ "Pin discipline" => "inputs.pins", "Changelog fragments" => "inputs.changelog", "Generate supported sanity environments" => "inputs.tox" }.each do |name, condition|
  raise "collection: #{name}: only the caller's input may leave it out" unless in_collection.call("collection", name)["if"] == condition
end
in_collection.call("sanity", "Run tox-ansible sanity environment")
raise "sanity: only the caller's input may skip it" unless jobs.dig("sanity", "if") == "inputs.tox"
{ "build" => ["Build the collection", 'ansible-galaxy collection build --force --output-path "$RUNNER_TEMP/dist"', "matrix.technology == 'Ansible'"],
  "integration" => ["Run every Molecule scenario", "molecule test --all", "matrix.how == 'molecule'"] }.each do |stage, (name, command, condition)|
  raise "#{stage}: #{name}, in the collection's directory" unless named.call(stage, name).slice("run", "if", "working-directory") == { "run" => command, "if" => condition, "working-directory" => "${{ matrix.folder }}" }
end
# No scenario is given a token that its caller has not asked for.
token = (gates["integration"]["on"] || gates["integration"][true]).dig("workflow_call", "inputs", "ansible-token")
raise "the token is off by default, and for the scenarios alone" unless token["default"] == false && gates.to_s.scan("github.token").size == 1 &&
  named.call("integration", "Run every Molecule scenario")["env"] == { "CI_GITHUB_TOKEN" => "${{ inputs.ansible-token && github.token || '' }}" }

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
on = { "COLLECTION" => "a/b", "PINS" => "true", "CHANGELOG" => "true", "TOX" => "true", "INTEGRATION" => "false", "MOLECULE" => "false" }
off = on.merge("PINS" => "false", "CHANGELOG" => "false", "TOX" => "false")
agree = ->(env, files) { step_run(body.call("The inputs agree"), env: env, files: files) }
bare = { "a/b/galaxy.yml" => "x\n" }
full = bare.merge("a/b/scripts/check_pins.py" => "", "a/b/changelogs/config.yaml" => "", "a/b/tox-ansible.ini" => "")
tests = { "a/b/tests/integration/test_a.py" => "", "a/b/extensions/molecule/one/molecule.yml" => "" }
{ "the standard layout" => [on, full], "every part of it" => [on.merge("INTEGRATION" => "true", "MOLECULE" => "true"), full.merge(tests)], "a collection without its parts" => [off, bare], "a part that is missing and on fails in its own step" => [on, bare] }.each do |what, (env, files)|
  ok, _, out = agree.call(env, files)
  raise "inputs: #{what} was refused: #{out}" unless ok
end
{ "a directory without a collection" => [on, {}, "holds no galaxy.yml"], "pins that are there and off" => [off, bare.merge("a/b/scripts/check_pins.py" => ""), "pins is off, and the collection has scripts/check_pins.py"],
  "fragments that are there and off" => [off, bare.merge("a/b/changelogs/config.yaml" => ""), "changelog is off"], "tests that are there and off" => [off, bare.merge("a/b/tox-ansible.ini" => ""), "tox is off"],
  "integration without tox" => [off.merge("INTEGRATION" => "true"), bare, "integration is on and tox is off"],
  "integration without tests" => [on.merge("INTEGRATION" => "true"), full, "integration is on, and the collection has no tests/integration"],
  "Molecule without a scenario" => [on.merge("MOLECULE" => "true"), full, "molecule is on, and the collection has no scenario"] }.each do |what, (env, files, message)|
  ok, _, out = agree.call(env, files)
  raise "inputs: #{what} was accepted" if ok || !out.include?("::error::") || !out.include?(message)
end

# A toolchain comes with its checksums, or not at all, and nothing of it is built here.
CHECKED = "python3 -m pip install --require-hashes --only-binary :all: -r a/pins.txt".freeze
{ { "python3" => "", "ansible-lint" => "" } => true, { "python3" => "" } => false }.each do |tools, wanted|
  ok, calls, out = step_run(body.call("Install toolchain"), env: { "REQUIREMENTS" => "a/pins.txt", "PATH" => nil }.compact, files: { "a/pins.txt" => "" }, tools: tools)
  ok = !out.include?("::error::a/pins.txt pins no ansible-lint") if ok && !wanted
  raise "the toolchain with #{tools.keys}: #{calls}\n#{out}" unless calls == [CHECKED] && (ok == wanted || ENV.fetch("PATH").split(":").any? { |dir| File.exist?(File.join(dir, "ansible-lint")) })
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
{ "sanity" => "Install toolchain" }.merge(gates.keys.to_h { |stage| [stage, "Install the toolchain of the collection"] }).each do |job, step|
  ok, calls, out = step_run(named.call(job, step)["run"], env: { "REQUIREMENTS" => "a/pins.txt" }, files: { "a/pins.txt" => "" }, tools: { "python3" => "" })
  raise "#{job}: the toolchain: #{calls}\n#{out}" unless ok && calls == [CHECKED]
end
# Every environment is made by the play of the very commit that the workflow is of, from the folder and the names of this job.
plays = jobs.flat_map { |name, job| (job["steps"] || []).select { |step| step["name"] == "Take every package from a list with checksums" }.map { |step| [name, step] } }.to_h
raise "tox runs in a job that makes no environment: #{plays.keys}" unless plays.keys == %w[sanity unit integration]
plays.each do |name, step|
  before = jobs[name]["steps"][jobs[name]["steps"].index(step) - 1]
  raise "#{name}: the play of another commit" unless before["with"].slice("repository", "ref", "path") == { "repository" => "${{ job.workflow_repository }}", "ref" => "${{ job.workflow_sha }}", "path" => "build/gate" } && before["if"] == step["if"]
  given = name == "sanity" ? ["${{ inputs.collection }}", "${{ matrix.env }}"] : ["${{ matrix.folder }}", "${{ steps.environments.outputs.names }}"]
  raise "#{name}: the play is told something else" unless step["run"] == "ansible-playbook get_sybers.pre_commit.install_environments" && step["working-directory"] == "build/gate" && step["env"].values_at("TOX_FOLDER", "TOX_NAMES", "CI_SOURCE") == [*given, "${{ github.workspace }}"]
end
# Where they are given to an environment, only what is in it counts as installed: a collection of the same repository is in sight.
given = jobs.values.flat_map { |job| job["steps"] || [] }.select { |step| step["run"].to_s.include?('-p "$RUNNER_TEMP/collections"') }
raise "an environment lacks what the repository holds" unless given.size == 3 && given.all? { |step| step.dig("env", "ANSIBLE_COLLECTIONS_PATH") == "${{ runner.temp }}/collections" }

puts "ansible workflow: ok"
