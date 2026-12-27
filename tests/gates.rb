# The gates of templates/ci.yml. No check of the tiers is lost, and each stands in one gate; the gate of a language
# finds it by its own files and passes where there are none; and no gate opens before the ones in front of it have
# passed. The conditions are read as GitHub reads them, and the scripts are run.
require "fileutils"
require "json"
require "open3"
require "tmpdir"
require "yaml"
require_relative "support/expression"

ROOT = File.expand_path("..", __dir__)
def load(path) = YAML.safe_load_file(File.join(ROOT, path))
def workflow(name) = load(".github/workflows/reusable-#{name}.yml")
def inputs(workflow) = (workflow["on"] || workflow[true]).dig("workflow_call", "inputs")
def fail!(message) = raise(message)
def checkout?(step) = step["uses"].to_s.start_with?("actions/checkout@")

def bash(script, env, dir)
  out, status = Open3.capture2e(env, "bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", script, chdir: dir)
  [status.success?, out]
end

# Runs a block in a repository that holds these files.
def repository(files)
  Dir.mktmpdir("gates-") do |dir|
    files.each do |path, text|
      FileUtils.mkdir_p(File.join(dir, File.dirname(path)))
      File.write(File.join(dir, path), text)
    end
    system("git", "init", "-q", dir, exception: true)
    system("git", "-C", dir, "add", "-A", exception: true)
    yield dir
  end
end

# Runs a step that finds something; returns [passed, its outputs, what it printed].
def search(step, files)
  repository(files) do |dir|
    output = File.join(dir, ".git/output")
    FileUtils.touch(output)
    ok, out = bash(step["run"], { "GITHUB_OUTPUT" => output, "GITHUB_STEP_SUMMARY" => File.join(dir, ".git/summary") }, dir)
    [ok, File.readlines(output, chomp: true).to_h { |line| line.split("=", 2) }, out]
  end
end

# ---- the files are what the generator writes, and every check of the tiers is in one of them word for word
WRITTEN = %w[screen lint-common lint-container].to_h { |name| [name, workflow(name)] }.freeze
printed, status = Open3.capture2("ruby", File.join(ROOT, ".github/scripts/gates.rb"), "--print")
fail!("the generator fails") unless status.success?
fail!("a check was changed in its own workflow alone: run .github/scripts/gates.rb") unless
  printed == WRITTEN.keys.map { |name| File.read(File.join(ROOT, ".github/workflows/reusable-#{name}.yml")) }.join
STEPS = WRITTEN.transform_values do |gate|
  fail!("a gate of short checks is one job, and may only read") unless gate["jobs"].size == 1 && gate["permissions"] == {} && gate["jobs"].values.first["permissions"] == { "contents" => "read" }
  gate["jobs"].values.first["steps"]
end.freeze
def step(gate, name) = STEPS[gate].find { |item| item["name"] == name } || fail!("#{gate}: no step #{name}")

HOOKS = "Every hook over every file"
RUNS = { "screen" => "The hooks of the screen over every file", "lint-common" => "Every other hook over every file" }.freeze
SET_UP = ["Checkout", "Which hooks run here", "Cache hook environments", "Install prek"].freeze
theirs = %w[lint docs latest-release openssf].flat_map { |name| workflow(name)["jobs"].values.flat_map { |job| Array(job["steps"]) } }
theirs += workflow("container").dig("jobs", "hadolint", "steps") + workflow("image-version").dig("jobs", "version", "steps")
theirs.reject { |item| checkout?(item) || item["name"] == HOOKS }.uniq { |item| item["name"] }.each do |item|
  holders = STEPS.select { |_, steps| steps.any? { |mine| mine["name"] == item["name"] } }.keys
  fail!("#{item['name']} stands in #{holders}") unless holders.size == 1 || (SET_UP.include?(item["name"]) && holders == RUNS.keys)
  env = (item["env"] || {}).transform_values { |value| value.to_s.gsub("inputs.grace-days", "inputs.latest-release-grace-days").gsub("needs.images.", "steps.dockerfiles.") }
  holders.each do |gate|
    mine = step(gate, item["name"])
    fail!("#{gate}: #{item['name']}: another check than that of its own workflow") unless mine["run"] == item["run"] && mine["uses"] == item["uses"] && (mine["env"] || {}).transform_values(&:to_s) == env
  end
end
script = theirs.find { |item| item["name"] == HOOKS }["run"]
RUNS.each do |gate, name|
  fail!("#{gate}: the hooks run as in the lint tier") unless step(gate, name)["run"] == script && step(gate, name)["env"] == { "SKIP" => "${{ steps.hooks.outputs.skip }}" }
  fail!("#{gate}: keeps its own hooks: the first to save would leave the other with half of them") unless step(gate, "Cache hook environments").dig("with", "key").start_with?("prek-#{gate.delete_prefix('lint-')}-")
end
WRITTEN.each do |name, gate|
  # An input means here what it means in the tier.
  known = inputs(workflow("lint")).merge(inputs(workflow("docs")))
  inputs(gate).each { |input, given| fail!("#{name}: the input #{input} is another than that of its tier") unless input == "version-arg" || given == known[input] }
end
fail!("an input of the tiers is lost") unless (%w[lint docs].flat_map { |name| inputs(workflow(name)).keys } - WRITTEN.values.flat_map { |gate| inputs(gate).keys }).empty?
depth = STEPS.transform_values { |steps| steps.first.dig("with", "fetch-depth") }
fail!("the whole history for secrets, and a change with its base for an image: #{depth}") unless depth == { "screen" => 0, "lint-common" => 1, "lint-container" => 2 }

# The steps of a gate that run, in order; `failing` names one that ends in a failure.
def steps_run(gate, failing: nil, given: {}, event: "pull_request", files: '["Dockerfile"]')
  outputs = { "repository" => { "outputs" => { "private" => "false" } }, "dockerfiles" => { "outputs" => { "dockerfiles" => files } } }
  values = inputs(WRITTEN[gate]).transform_values { |input| input["default"] }.merge("version-arg" => "V").merge(given)
  failed = false
  STEPS[gate].select do |item|
    runs = Expression.new({ "inputs" => values, "github" => { "event_name" => event }, "steps" => outputs }, "success" => !failed, "failure" => failed).runs?(item["if"])
    failed ||= runs && item["name"] == failing
    runs
  end.map { |item| item["name"] }
end
STEPS.each do |gate, steps|
  names = steps.map { |item| item["name"] }
  fail!("#{gate}: a step runs never: #{names - steps_run(gate)}") unless steps_run(gate) == names
  (names - ["Checkout"]).each { |name| fail!("#{gate}: after #{name} failed the others still report") unless steps_run(gate, failing: name) == names }
end
{ ["screen", { "structure" => false }] => ["Must-have files"], ["screen", { "common-hooks" => false }] => ["The hooks that every repository runs are there"],
  ["screen", { "latest-release" => false }] => ["Every pin names the latest release", "Dependabot looks for the next one"],
  ["lint-common", { "markdown" => false }] => ["Require the markdownlint-cli2 hook in .pre-commit-config.yaml", "Markdown style"],
  ["lint-common", { "links" => false }] => ["Install lychee (checksum pinned)", "Relative links and anchors"],
  ["lint-common", { "comment-budget" => 0 }] => ["Install scc (checksum pinned)", "Count comment and code lines", "Hold every file and the repository to the budget"],
  ["lint-container", { "version-arg" => "" }] => ["Hold every Dockerfile to its version"] }.each do |(gate, given), gone|
  fail!("#{gate}: #{given}: #{steps_run(gate) - steps_run(gate, given: given)}") unless steps_run(gate) - steps_run(gate, given: given) == gone
end
fail!("a title is a pull request's") unless steps_run("screen") - steps_run("screen", event: "push") == ["Conventional Commit title"]
fail!("without a Dockerfile there is nothing for hadolint") unless steps_run("lint-container", files: "[]", given: { "version-arg" => "" }) == ["Checkout", "Find the Dockerfiles"]

# ---- every hook runs in one gate
def hooks_of(gate, ids, left_out: "no-commit-to-branch,markdownlint-cli2", file: ".github/.pre-commit-config.yaml")
  which = step(gate, "Which hooks run here")
  repository(file => YAML.dump("repos" => ids.map { |id| { "repo" => "local", "hooks" => [{ "id" => id }] } })) do |dir|
    ok, out = bash(which["run"], which["env"].merge("LEFT_OUT" => left_out, "GITHUB_OUTPUT" => File.join(dir, ".git/output")), dir)
    fail!("which hooks: #{out}") unless ok
    ids - File.read(File.join(dir, ".git/output")).strip.delete_prefix("skip=").split(",")
  end
end
OWN = load(".github/.pre-commit-config.yaml")["repos"].flat_map { |repo| repo["hooks"].map { |hook| hook["id"] } }.freeze
first, second = RUNS.keys.map { |gate| hooks_of(gate, OWN) }
fail!("a hook runs in two gates: #{first & second}") unless (first & second).empty?
# The history scan stands for gitleaks, the docs for Markdown, and the gates of two languages for theirs.
fail!("a hook runs in none: #{OWN - first - second}") unless (OWN - first - second).sort == %w[ansible-lint gitleaks golangci-lint-config-verify markdownlint-cli2 no-commit-to-branch]
fail!("the screen: #{first}") unless first.sort == step("screen", "Which hooks run here").dig("env", "EARLY").split(" ").sort
fail!("what the caller leaves out runs nowhere") unless RUNS.keys.map { |gate| hooks_of(gate, %w[zizmor yamllint mine], left_out: "zizmor,mine", file: ".pre-commit-config.yaml") } == [[], %w[yamllint]]

# ---- containers are found by their Dockerfiles
FIND_DOCKERFILES = step("lint-container", "Find the Dockerfiles")
wanted = ["Dockerfile", "a/Dockerfile.debug", "a/b.Dockerfile", "c d/Containerfile"]
others = %w[a/Dockerfile.j2 Dockerfile.dockerignore testdata/Dockerfile x/vendor/Dockerfile MyDockerfile docs/Dockerfiles.md]
ok, found, out = search(FIND_DOCKERFILES, (wanted + others).to_h { |file| [file, "FROM scratch\n"] })
fail!("the Dockerfiles: #{out}") unless ok && JSON.parse(found["dockerfiles"]).sort == wanted.sort
ok, found, out = search(FIND_DOCKERFILES, { "README.md" => "x\n" })
fail!("without one it says so and passes: #{out}") unless ok && found == { "dockerfiles" => "[]" } && out.include?("There is no Dockerfile here")

# ---- Go and Ansible are found by the files they are managed with, and what is only half there is refused
FIND = { "Go" => "lint-go", "Ansible" => "lint-ansible" }.transform_values { |name| workflow(name).dig("jobs", "find", "steps").find { |item| item["id"] == "find" } }.freeze
PINNED = YAML.dump("repos" => %w[https://github.com/golangci/golangci-lint https://github.com/ansible/ansible-lint].map { |repo| { "repo" => repo, "rev" => "v1.2.3", "hooks" => [{ "id" => "x" }] } })
# Returns what a gate finds in a repository with these files, and the files that it names as missing.
def found(language, files)
  ok, written, out = search(FIND[language], files)
  named = out.lines.grep(/^::/).map { |line| line[/\A::error title=#{language}::#{language} is here, and (.+?) is missing\. \S/, 1] || fail!("not a missing file: #{line}") }
  fail!("#{language}: it has to fail when a file is missing, and only then: #{ok}\n#{out}") unless ok == named.empty?
  here = language == "Go" ? { "true" => true, "false" => false }.fetch(written["here"]) : JSON.parse(written["parts"])
  fail!("the two lists differ: #{written}") unless language == "Go" || JSON.parse(written["collections"]) == here.keys.sort
  [here, named.sort]
end
def missing(language, files) = found(language, files).last
def found_go(files) = found("Go", files)
def found_ansible(files) = found("Ansible", files)

{ "Go" => false, "Ansible" => {} }.each do |language, none|
  fail!("#{language}: nothing is here, and it passes") unless found(language, { "README.md" => "x\n", "a.go" => "package a\n", "play.yml" => "---\n" }) == [none, []]
  %w[testdata vendor third_party a/node_modules].each do |folder|
    files = %w[go.mod go.sum galaxy.yml ansible.cfg].to_h { |file| ["#{folder}/x/#{file}", "x\n"] }
    fail!("#{language}: what lies in #{folder} is not the repository's") unless found(language, files) == [none, []]
  end
end
fail!("a language says nothing of another") unless found_go({ "galaxy.yml" => "x\n" }) == [false, []] && found_ansible({ "go.mod" => "module m\n" }) == [{}, []]

GO_FILES = { "go.mod" => "module m\n\nrequire example.com/x v1.0.0\n", "go.sum" => "x\n", ".golangci.yml" => "x\n", ".pre-commit-config.yaml" => PINNED }.freeze
fail!("Go: a whole module lacks nothing: #{found_go(GO_FILES)}") unless found_go(GO_FILES) == [true, []]
GO_FILES.each_key do |file|
  named = file == ".pre-commit-config.yaml" ? ["https://github.com/golangci/golangci-lint"] : [file]
  here, gone = found_go(GO_FILES.except(file))
  fail!("Go: without #{file}: #{[here, gone]}") unless here && gone == named
end
fail!("Go: a module that requires nothing has no go.sum") unless missing("Go", GO_FILES.except("go.sum").merge("go.mod" => "module m\n\ngo 1.27\n")) == []
fail!("Go: a block of requirements needs one") unless missing("Go", GO_FILES.except("go.sum").merge("go.mod" => "module m\n\nrequire (\n\tx v1\n)\n")) == ["go.sum"]
nested = { "a/b/go.mod" => "module m\nrequire x v1\n", ".pre-commit-config.yaml" => PINNED }
fail!("Go: a module in a folder: #{missing("Go", nested)}") unless missing("Go", nested) == ["a/b/.golangci.yml", "a/b/go.sum"]
%w[.golangci.yml .github/.golangci.yml a/.golangci.toml a/b/.golangci.yaml].each do |config|
  fail!("Go: golangci-lint finds #{config}") unless missing("Go", nested.merge("a/b/go.sum" => "x\n", config => "x\n")) == []
end

ANSIBLE_FILES = %w[ansible.cfg galaxy.yml requirements.yml test-requirements.txt tox-ansible.ini changelogs/config.yaml scripts/check_pins.py].to_h { |file| [file, "x\n"] }.merge(".github/.pre-commit-config.yaml" => PINNED).freeze
WHOLE = { "requirements" => "test-requirements.txt", "core" => false, "tox" => true, "changelog" => true, "pins" => true }.freeze
fail!("Ansible: a whole collection: #{found_ansible(ANSIBLE_FILES)}") unless found_ansible(ANSIBLE_FILES) == [{ "." => WHOLE }, []]
%w[ansible.cfg requirements.yml test-requirements.txt].each { |file| fail!("Ansible: without #{file}: #{missing("Ansible", ANSIBLE_FILES.except(file))}") unless missing("Ansible", ANSIBLE_FILES.except(file)) == [file] }
fail!("Ansible: ansible.cfg alone finds it too") unless found_ansible({ "ansible.cfg" => "x\n", ".pre-commit-config.yaml" => PINNED }) == [{}, ["galaxy.yml"]]
fail!("Ansible: the version of ansible-lint") unless missing("Ansible", ANSIBLE_FILES.except(".github/.pre-commit-config.yaml")) == ["https://github.com/ansible/ansible-lint"]
# A part of the layout runs where its file is, and is no fault where it is not.
{ "tox" => "tox-ansible.ini", "changelog" => "changelogs/config.yaml", "pins" => "scripts/check_pins.py" }.each do |part, file|
  fail!("Ansible: without #{file}: #{found_ansible(ANSIBLE_FILES.except(file))}") unless found_ansible(ANSIBLE_FILES.except(file)) == [{ "." => WHOLE.merge(part => false) }, []]
end
# The toolchain is the nearest file, and its own pin of ansible-core counts.
{ { "requirements.txt" => "ansible-core==2.21.7\n" } => ["requirements.txt", true], { "requirements.txt" => "ansible-core>=2.19\n" } => ["requirements.txt", false],
  { "requirements.txt" => "ansible-core==2\n", "test-requirements.txt" => "ansible-core-x==1\n" } => ["test-requirements.txt", false] }.each do |files, (toolchain, core)|
  ansible, = found_ansible(ANSIBLE_FILES.except("test-requirements.txt").merge(files))
  fail!("Ansible: #{files}: #{ansible}") unless ansible["."].values_at("requirements", "core") == [toolchain, core]
end
# Two collections, each with what it has itself.
mixed = { ".pre-commit-config.yaml" => PINNED, "ansible.cfg" => "x\n", "test-requirements.txt" => "x\n", "a b/galaxy.yml" => "x\n", "a b/requirements.yml" => "x\n", "a b/tox-ansible.ini" => "x\n",
          "c/galaxy.yml" => "x\n", "c/requirements.yml" => "x\n", "c/requirements.txt" => "x\n", "c/ansible.cfg" => "x\n" }
bare = { "requirements" => "test-requirements.txt", "core" => false, "tox" => false, "changelog" => false, "pins" => false }
fail!("two collections: #{found_ansible(mixed)}") unless found_ansible(mixed) == [{ "a b" => bare.merge("tox" => true), "c" => bare.merge("requirements" => "c/requirements.txt") }, []]
fail!("everything that is missing is named at once") unless missing("Go", { "go.sum" => "x\n" }).size == 3 && missing("Ansible", { "c/galaxy.yml" => "x\n" }).size == 4
hostile = { "a\n::add-mask::x/go.mod" => "module m\nrequire x v1\n", "a\n::add-mask::x/galaxy.yml" => "x\n", ".golangci.yml" => "x\n", ".pre-commit-config.yaml" => PINNED }
fail!("a hostile name passed for a command") unless missing("Go", hostile).size == 1 && missing("Ansible", hostile).size == 3

# ---- the gate of a language runs what it found, and passes where it found nothing
# The jobs of a workflow as GitHub would run them. `ends` says how a job ends that runs; every other one succeeds.
def jobs_run(jobs, context: {}, outputs: {}, ends: {})
  done = {}
  calls = {}
  jobs.each do |id, job|
    waits = Array(job["needs"])
    fail!("#{id} stands before a job it waits for") unless (waits - done.keys).empty?
    results = waits.map { |name| done[name]["result"] }
    here = context.merge("needs" => done.slice(*waits))
    asked = Expression.new(here, "success" => results.all?("success"), "failure" => results.include?("failure"))
    runs = asked.runs?(job["if"])
    done[id] = { "result" => runs ? ends.fetch(id, "success") : "skipped", "outputs" => outputs.fetch(id, {}) }
    next unless runs
    matrix = job.dig("strategy", "matrix")&.first
    calls[id] = matrix ? asked.fill(matrix.last).map { |item| (job["with"] || {}).transform_values { |text| Expression.new(here.merge("matrix" => { matrix.first => item })).fill(text) } } : [(job["with"] || {}).transform_values { |text| asked.fill(text) }]
  end
  [done.transform_values { |job| job["result"] }, calls]
end

GO, ANSIBLE = workflow("lint-go"), workflow("lint-ansible")
go = ->(here, **more) { jobs_run(GO["jobs"], context: { "inputs" => { "tags" => "slow", "vet-flags" => "", "get-accessors" => false } }, outputs: { "find" => here }, **more) }
fail!("Go is here") unless go.call({ "here" => "true" }) == [{ "find" => "success", "lint" => "success" }, { "find" => [{}], "lint" => [{ "stage" => "lint", "tags" => "slow", "vet-flags" => "", "get-accessors" => false }] }]
fail!("Go is not here") unless go.call({ "here" => "false" }).first == { "find" => "success", "lint" => "skipped" }
fail!("a search that gave no answer lets nothing off") unless go.call({}).first["lint"] == "success"
fail!("a module that is half there is not linted") unless go.call({ "here" => "true" }, ends: { "find" => "failure" }).first["lint"] == "skipped"

PARTS = { "a" => bare.merge("core" => true), "b/c" => WHOLE }.freeze
ansible = ->(parts, **more) { jobs_run(ANSIBLE["jobs"], context: { "inputs" => { "ansible-core" => "2.0", "python" => "3" } }, outputs: { "find" => { "collections" => JSON.generate(parts.keys), "parts" => JSON.generate(parts) } }, **more) }
results, calls = ansible.call(PARTS)
want = PARTS.map { |folder, parts| parts.slice("requirements", "pins", "changelog", "tox").merge("stage" => "lint", "collection" => folder, "ansible-core" => parts["core"] ? "" : "2.0", "python" => "3") }
fail!("each collection is linted with what it has: #{calls['lint']}") unless results["lint"] == "success" && calls["lint"].map { |call| call.sort.to_h } == want.map { |call| call.sort.to_h }
fail!("Ansible is not here") unless ansible.call({}).first == { "find" => "success", "lint" => "skipped" }
fail!("a collection that is half there is not linted") unless ansible.call(PARTS, ends: { "find" => "failure" }).first["lint"] == "skipped"
{ "lint-go" => ["go", GO, []], "lint-ansible" => ["ansible", ANSIBLE, ["ansible-core"]] }.each do |name, (gate, mine, reworded)|
  inputs(mine).each do |input, given|
    alike = [given, inputs(workflow(gate))[input]].map { |item| reworded.include?(input) ? item.except("description") : item }
    fail!("#{name}: the input #{input} is another than that of its gate") unless alike.uniq.size == 1
  end
  output = mine.dig("jobs", "find", "outputs")
  fail!("#{name}: what it found is no output") unless output.all? { |key, value| value == "${{ steps.find.outputs.#{key} }}" }
end

# The two gates run their linting alone where they are asked to, and everything where they are not.
{ "go" => %w[modules lint], "ansible" => %w[collection sanity] }.each do |name, linting|
  gate = workflow(name)
  fail!("#{name}: a caller that says nothing gets the whole gate") unless inputs(gate).dig("stage", "default") == "all"
  on = { "tox" => true, "molecule" => true, "integration" => true, "vuln" => true, "fuzz-seconds" => 30 }
  { "lint" => linting, "all" => gate["jobs"].keys - ["fuzz-issues"] }.each do |stage, expected|
    bare_jobs = gate["jobs"].transform_values { |job| job.slice("needs", "if") }
    results, = jobs_run(bare_jobs, context: { "inputs" => on.merge("stage" => stage) })
    fail!("#{name}: #{stage}: #{results}") unless results.select { |_, result| result == "success" }.keys.sort == expected.sort
  end
end

# ---- the caller: a workflow is the gate for the next, and only the caller knows the order
CALLER = load("templates/ci.yml")["jobs"]
CHAIN = { "screen" => [], "lint" => %w[screen], "lint-go" => %w[lint], "lint-ansible" => %w[lint], "lint-container" => %w[lint] }.freeze
fail!("ci.yml: the order: #{CALLER.transform_values { |job| Array(job['needs']) }}") unless CALLER.except("all_green").transform_values { |job| Array(job["needs"]) } == CHAIN
CALLER.except("all_green").each do |id, job|
  fail!("#{id}: one job is one gate, with no condition of its own") unless job.keys - %w[needs uses permissions with] == [] && job["uses"].match?(%r{/reusable-(screen|lint-[a-z]+)\.yml@})
end
%w[screen lint-common lint-go lint-ansible lint-container].each do |name|
  text = File.read(File.join(ROOT, ".github/workflows/reusable-#{name}.yml"))
  called = text.scan(%r{uses: \./\.github/workflows/reusable-([a-z-]+)\.yml}).flatten
  fail!("#{name} calls another gate: #{called}") unless (called - %w[go ansible]).empty?
end
green = CALLER.fetch("all_green")
fail!("all_green waits for every gate, always") unless green["needs"].sort == CHAIN.keys.sort && green["if"] == "${{ always() }}" && green["name"] == "all_green" && green["permissions"] == { "contents" => "none" }
passes = ->(results) { bash(green["steps"].first["run"], { "RESULTS" => results.join(" ") }, ROOT).first }
opened = jobs_run(CALLER).first
fail!("every gate opens when all pass: #{opened}") unless opened.values.uniq == ["success"] && passes.call(opened.except("all_green").values)
behind = ->(id) { CHAIN.select { |_, needs| needs.include?(id) }.keys.flat_map { |name| [name, *behind.call(name)] } }
CHAIN.keys.product(%w[failure cancelled]).each do |id, ending|
  results = jobs_run(CALLER, ends: { id => ending }).first
  shut = results.select { |_, result| result == "skipped" }.keys
  fail!("#{id} ends in #{ending}, and what stays shut is #{shut}") unless shut.sort == behind.call(id).uniq.sort
  fail!("#{id} ends in #{ending}, and all_green passes") if passes.call(results.except("all_green").values)
end
# BalrogsGate goes through the same gates in the same order.
own = load(".github/workflows/ci.yml")["jobs"]
CHAIN.except("lint").merge("lint-common" => %w[screen]).each do |id, needs|
  wanted = needs.map { |name| name == "lint" ? "lint-common" : name }
  fail!("BalrogsGate's own #{id} waits for #{own.dig(id, 'needs')}") unless (wanted - own.dig(id, "needs")).empty? && own.dig(id, "uses") == "./.github/workflows/reusable-#{id}.yml"
end
puts "gates: ok"
