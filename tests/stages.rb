# The staged gate (reusable-gate.yml) and its first two stages (reusable-screen.yml): no check of the tiers is lost,
# each runs in one stage, and no stage starts before the one in front of it has passed. The conditions are read as
# GitHub reads them and the scripts are run, for a public and a private repository, whatever ends how.
require "fileutils"
require "json"
require "open3"
require "tmpdir"
require "yaml"
require_relative "support/expression"

ROOT = File.expand_path("..", __dir__)
def load(name) = YAML.safe_load_file(File.join(ROOT, ".github/workflows/#{name}"))
def inputs(workflow) = (workflow["on"] || workflow[true]).dig("workflow_call", "inputs")
def fail!(message) = raise(message)
def checkout?(step) = step["uses"].to_s.start_with?("actions/checkout@")

def bash(script, env, dir)
  out, status = Open3.capture2e(env, "bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", script, chdir: dir)
  [status.success?, out]
end

# ---- the file is what the generator writes, and every check of the tiers is in it word for word
written, status = Open3.capture2("ruby", File.join(ROOT, ".github/scripts/stages.rb"), "--print")
fail!("the generator fails") unless status.success?
fail!("a check was changed in its own workflow alone: run .github/scripts/stages.rb") unless written == File.read(File.join(ROOT, ".github/workflows/reusable-screen.yml"))
SCREEN = load("reusable-screen.yml")
JOB = SCREEN["jobs"].values.first
STEPS = JOB["steps"]
fail!("the first two stages are one job each, and it may only read") unless SCREEN["jobs"].size == 1 && JOB["permissions"] == { "contents" => "read" } && SCREEN["permissions"] == {}
def step(name) = STEPS.find { |item| item["name"] == name } || fail!("no step #{name}")

HOOKS = "Every hook over every file"
EARLY_HOOKS, LATER_HOOKS = "The hooks of the screen over every file", "Every other hook over every file"
theirs = %w[lint docs latest-release openssf].flat_map { |name| load("reusable-#{name}.yml")["jobs"].values.flat_map { |job| Array(job["steps"]) } }
theirs += [["go", "lint", "gofmt"], ["container", "hadolint", nil], ["image-version", "version", nil]]
          .flat_map { |name, job, only| load("reusable-#{name}.yml").dig("jobs", job, "steps").select { |item| only.nil? || item["name"] == only } }
theirs.reject { |item| checkout?(item) || item["name"] == HOOKS }.each do |item|
  mine = step(item["name"])
  env = (item["env"] || {}).transform_values { |value| value.to_s.gsub("inputs.grace-days", "inputs.latest-release-grace-days").gsub("needs.images.", "steps.dockerfiles.") }
  fail!("#{item['name']}: another check than that of its own workflow") unless mine["run"] == item["run"] && mine["uses"] == item["uses"] && (mine["env"] || {}).transform_values(&:to_s) == env
end
run = theirs.find { |item| item["name"] == HOOKS }["run"]
fail!("the hooks run as in the lint tier") unless [EARLY_HOOKS, LATER_HOOKS].all? { |name| step(name)["run"] == run }

# ---- which step runs in which stage
DEFAULTS = inputs(SCREEN).transform_values { |input| input["default"] }.freeze
FIND = "Find the languages by their own files"
OFTEN = ["Checkout", FIND, "Which hook runs in which stage", "Cache hook environments", "Install prek"].freeze

# The steps that run, in order; `failing` names the ones that end in a failure.
def steps_run(stage, failing: [], given: {}, event: "pull_request", go: true)
  outputs = { "languages" => { "outputs" => { "go" => go.to_s, "collections" => "[]" } }, "repository" => { "outputs" => { "private" => "false" } }, "dockerfiles" => { "outputs" => { "dockerfiles" => '["Dockerfile"]' } } }
  context = { "inputs" => DEFAULTS.merge("stage" => stage, "version-arg" => "V").merge(given), "github" => { "event_name" => event }, "steps" => outputs }
  failed = false
  STEPS.select do |item|
    runs = Expression.new(context, "success" => !failed, "failure" => failed).runs?(item["if"])
    failed ||= runs && failing.include?(item["name"])
    (outputs[item["id"]] ||= {})["outcome"] = runs ? (failing.include?(item["name"]) ? "failure" : "success") : "skipped" if item["id"]
    runs
  end.map { |item| item["name"] }
end

screen, lint, both = %w[screen lint both].map { |stage| steps_run(stage) }
fail!("a step runs in no stage: #{STEPS.map { |item| item['name'] } - both}") unless both == STEPS.map { |item| item["name"] }
fail!("both stages at once are the two after each other") unless (screen + lint).uniq.sort == both.sort
twice = (screen & lint) - OFTEN
fail!("these run in both stages: #{twice}") unless twice.empty?
fail!("what is here is found before anything else") unless screen[1] == FIND
fail!("secrets, workflows and policy are the screen") unless (["Scan every commit", "Must-have files", "Conventional Commit title", "Every pin names the latest release", "A vulnerability can be reported", EARLY_HOOKS] - screen).empty?
fail!("the rest is the lint") unless (["Markdown style", "Relative links and anchors", "Spelling in documentation", "gofmt", "Lint the Dockerfile of every image", "Hold every Dockerfile to its version", "Hold every file and the repository to the budget", LATER_HOOKS] - lint).empty?

# A check that fails keeps none of its own stage from reporting, and all of the next from starting.
checks = ->(names) { names - OFTEN - ["The screen passed"] }
checks.call(screen).each do |name|
  fail!("screen: after #{name} failed the others still report") unless steps_run("screen", failing: [name]) == screen
  fail!("both: #{name} failed, and the lint started: #{steps_run('both', failing: [name]) - screen}") unless steps_run("both", failing: [name]) == screen
end
checks.call(lint).each do |name|
  fail!("lint: after #{name} failed the others still report") unless steps_run("lint", failing: [name]) == lint
  fail!("both: after #{name} failed the others still report") unless steps_run("both", failing: [name]) == both
end
fail!("without its hooks prepared the lint has not run") unless (steps_run("lint", failing: ["Install prek"]) & checks.call(lint)).empty?

# Each switch of the tiers switches off its own checks, and what a repository lacks is not looked for.
{ { "structure" => false } => ["Must-have files"], { "common-hooks" => false } => ["The hooks that every repository runs are there"],
  { "latest-release" => false } => ["Every pin names the latest release", "Dependabot looks for the next one"],
  { "markdown" => false } => ["Require the markdownlint-cli2 hook in .pre-commit-config.yaml", "Markdown style"],
  { "links" => false } => ["Install lychee (checksum pinned)", "Relative links and anchors"], { "version-arg" => "" } => ["Hold every Dockerfile to its version"],
  { "comment-budget" => 0 } => ["Install scc (checksum pinned)", "Count comment and code lines", "Hold every file and the repository to the budget"] }.each do |given, gone|
  fail!("#{given}: #{both - steps_run('both', given: given)}") unless both - steps_run("both", given: given) == gone
end
fail!("a title is a pull request's") unless both - steps_run("both", event: "push") == ["Conventional Commit title"]
fail!("without a Go module there is nothing for gofmt") unless both - steps_run("both", go: false) == ["Set up Go for gofmt", "gofmt"]
fail!("a language that is only half there stops the screen from passing") unless steps_run("both", failing: [FIND]) == screen

# The environments of the hooks are kept for each stage: the first to save would leave the other with half of them.
fail!("each stage has a cache of its own") unless step("Cache hook environments").dig("with", "key").start_with?("prek-${{ inputs.stage }}-")
# The search for secrets needs the whole history, and so does a push that is compared with what was there before.
depth = ->(stage) { Expression.new({ "inputs" => { "stage" => stage } }).fill(STEPS.first.dig("with", "fetch-depth")) }
fail!("the depth of the checkout: #{%w[screen lint both].map(&depth)}") unless %w[screen lint both].map(&depth) == %w[0 2 0]

# ---- which hook runs in which stage
WHICH = step("Which hook runs in which stage")
def hooks(ids, on: [], left_out: DEFAULTS["skip-hooks"], file: ".github/.pre-commit-config.yaml")
  Dir.mktmpdir("hooks-") do |dir|
    FileUtils.mkdir_p(File.join(dir, File.dirname(file)))
    File.write(File.join(dir, file), YAML.dump("repos" => ids.map { |id| { "repo" => "local", "hooks" => [{ "id" => id }] } }))
    env = WHICH["env"].merge("LEFT_OUT" => left_out, "GO" => on.include?("go").to_s, "COLLECTIONS" => on.include?("ansible") ? '["."]' : "[]", "GITHUB_OUTPUT" => File.join(dir, "output"))
    ok, out = bash(WHICH["run"], env, dir)
    fail!("which hook: #{out}") unless ok
    skipped = File.readlines(File.join(dir, "output"), chomp: true).to_h { |line| line.split("=", 2) }.transform_values { |list| list.split(",") }
    [ids - skipped["screen"], ids - skipped["lint"]]
  end
end
OWN = YAML.safe_load_file(File.join(ROOT, ".github/.pre-commit-config.yaml"))["repos"].flat_map { |repo| repo["hooks"].map { |hook| hook["id"] } }.freeze
early = WHICH.dig("env", "EARLY").split(" ")
fail!("the list of the screen has a line of its own in it, and names are told apart by a space") unless WHICH.dig("env", "EARLY").match?(/\A\S+( \S+)*\z/)
first, second = hooks(OWN)
fail!("a hook runs in two stages: #{first & second}") unless (first & second).empty?
fail!("a hook runs in none: #{OWN - first - second}") unless (OWN - first - second).sort == %w[gitleaks markdownlint-cli2 no-commit-to-branch]
fail!("the screen: #{first}") unless first.sort == early.sort
_, second = hooks(OWN, on: %w[go ansible])
fail!("the linting of a language runs in the third stage") unless (second & %w[ansible-lint golangci-lint-config-verify]).empty?
_, second = hooks(OWN, on: %w[go])
fail!("a hook without a third stage of its own stays") unless second.include?("ansible-lint") && !second.include?("golangci-lint-config-verify")
first, second = hooks(%w[zizmor yamllint mine], left_out: "zizmor,mine", file: ".pre-commit-config.yaml")
fail!("what the caller leaves out runs in no stage: #{[first, second]}") unless first == [] && second == %w[yamllint]
{ EARLY_HOOKS => "screen", LATER_HOOKS => "lint" }.each { |name, list| fail!("#{name}: another list") unless step(name)["env"] == { "SKIP" => "${{ steps.hooks.outputs.#{list} }}" } }

# ---- the languages are found by the files they are managed with, and one that is only half there is refused
SEARCH = step(FIND)
PINNED = YAML.dump("repos" => %w[https://github.com/golangci/golangci-lint https://github.com/ansible/ansible-lint].map { |repo| { "repo" => repo, "rev" => "v1.2.3", "hooks" => [{ "id" => "x" }] } })
# Returns what is found in a repository with these files, and the files that are named as missing.
def found(files)
  Dir.mktmpdir("languages-") do |dir|
    files.each do |path, text|
      FileUtils.mkdir_p(File.join(dir, File.dirname(path)))
      File.write(File.join(dir, path), text)
    end
    system("git", "init", "-q", dir, exception: true)
    system("git", "-C", dir, "add", "-A", exception: true)
    ok, out = bash(SEARCH["run"], { "GITHUB_OUTPUT" => File.join(dir, ".git/output"), "GITHUB_STEP_SUMMARY" => File.join(dir, ".git/summary") }, dir)
    named = out.lines.grep(/^::/).map { |line| line[/\A::error title=(?:Go|Ansible)::(?:Go|Ansible) is here, and (.+?) is missing\. \S/, 1] || fail!("not a missing file: #{line}") }
    fail!("the search has to fail when a file is missing, and only then: #{ok}\n#{out}") unless ok == named.empty?
    written = File.readlines(File.join(dir, ".git/output"), chomp: true).to_h { |line| line.split("=", 2) }
    fail!("it wrote something else: #{written.keys}") unless written.keys == %w[go collections ansible] && %w[true false].include?(written["go"])
    collections, ansible = written.values_at("collections", "ansible").map { |text| JSON.parse(text) }
    fail!("the two lists differ: #{collections}, #{ansible.keys}") unless collections == ansible.keys.sort
    [written["go"] == "true", ansible, named.sort]
  end
end
def missing(files) = found(files).last
%w[go collections ansible].each { |name| fail!("#{name} is no output") unless JOB.dig("outputs", name) == "${{ steps.languages.outputs.#{name} }}" && (SCREEN["on"] || SCREEN[true]).dig("workflow_call", "outputs", name, "value") == "${{ jobs.checks.outputs.#{name} }}" }

NOTHING = [false, {}, []].freeze
fail!("a repository without a language: #{found({ 'README.md' => "x\n" })}") unless found({ "README.md" => "x\n", "a.go" => "package a\n", "play.yml" => "---\n" }) == NOTHING
%w[testdata vendor third_party a/node_modules].each do |folder|
  fail!("what lies in #{folder} is not the repository's") unless found({ "#{folder}/x/go.mod" => "module m\n", "#{folder}/x/galaxy.yml" => "x\n", "#{folder}/ansible.cfg" => "x\n" }) == NOTHING
end

GO_FILES = { "go.mod" => "module m\n\nrequire example.com/x v1.0.0\n", "go.sum" => "x\n", ".golangci.yml" => "x\n", ".pre-commit-config.yaml" => PINNED }.freeze
fail!("Go: a whole module lacks nothing: #{found(GO_FILES)}") unless found(GO_FILES) == [true, {}, []]
GO_FILES.each_key do |file|
  named = file == ".pre-commit-config.yaml" ? ["https://github.com/golangci/golangci-lint"] : [file]
  here, _, gone = found(GO_FILES.except(file))
  fail!("Go: without #{file}: #{[here, gone]}") unless here && gone == named
end
fail!("Go: a module that requires nothing has no go.sum") unless missing(GO_FILES.except("go.sum").merge("go.mod" => "module m\n\ngo 1.27\n")) == []
fail!("Go: a block of requirements needs one") unless missing(GO_FILES.except("go.sum").merge("go.mod" => "module m\n\nrequire (\n\tx v1\n)\n")) == ["go.sum"]
nested = { "a/b/go.mod" => "module m\nrequire x v1\n", ".pre-commit-config.yaml" => PINNED }
fail!("Go: a module in a folder: #{missing(nested)}") unless missing(nested) == ["a/b/.golangci.yml", "a/b/go.sum"]
%w[.golangci.yml .github/.golangci.yml a/.golangci.toml a/b/.golangci.yaml].each do |config|
  fail!("Go: golangci-lint finds #{config}") unless missing(nested.merge("a/b/go.sum" => "x\n", config => "x\n")) == []
end

ANSIBLE_FILES = %w[ansible.cfg galaxy.yml requirements.yml test-requirements.txt tox-ansible.ini changelogs/config.yaml scripts/check_pins.py].to_h { |file| [file, "x\n"] }.merge(".github/.pre-commit-config.yaml" => PINNED).freeze
WHOLE = { "requirements" => "test-requirements.txt", "core" => false, "tox" => true, "changelog" => true, "pins" => true }.freeze
fail!("Ansible: a whole collection: #{found(ANSIBLE_FILES)}") unless found(ANSIBLE_FILES) == [false, { "." => WHOLE }, []]
%w[ansible.cfg requirements.yml test-requirements.txt].each { |file| fail!("Ansible: without #{file}: #{missing(ANSIBLE_FILES.except(file))}") unless missing(ANSIBLE_FILES.except(file)) == [file] }
fail!("Ansible: ansible.cfg alone finds it too") unless found({ "ansible.cfg" => "x\n", ".pre-commit-config.yaml" => PINNED }) == [false, {}, ["galaxy.yml"]]
fail!("Ansible: the version of ansible-lint") unless missing(ANSIBLE_FILES.except(".github/.pre-commit-config.yaml")) == ["https://github.com/ansible/ansible-lint"]
# A part of the layout runs where its file is, and is no fault where it is not.
{ "tox" => "tox-ansible.ini", "changelog" => "changelogs/config.yaml", "pins" => "scripts/check_pins.py" }.each do |part, file|
  fail!("Ansible: without #{file}: #{found(ANSIBLE_FILES.except(file))}") unless found(ANSIBLE_FILES.except(file)) == [false, { "." => WHOLE.merge(part => false) }, []]
end
# The toolchain is the nearest file, and its own pin of ansible-core counts.
{ { "requirements.txt" => "ansible-core==2.21.7\n" } => ["requirements.txt", true], { "requirements.txt" => "ansible-core>=2.19\n" } => ["requirements.txt", false],
  { "requirements.txt" => "ansible-core==2\n", "test-requirements.txt" => "ansible-core-x==1\n" } => ["test-requirements.txt", false] }.each do |files, (toolchain, core)|
  _, ansible, = found(ANSIBLE_FILES.except("test-requirements.txt").merge(files))
  fail!("Ansible: #{files}: #{ansible}") unless ansible["."].values_at("requirements", "core") == [toolchain, core]
end
# Two collections beside a module, each with what it has itself.
mixed = GO_FILES.merge("ansible.cfg" => "x\n", "test-requirements.txt" => "x\n", "a b/galaxy.yml" => "x\n", "a b/requirements.yml" => "x\n", "a b/tox-ansible.ini" => "x\n",
                       "c/galaxy.yml" => "x\n", "c/requirements.yml" => "x\n", "c/requirements.txt" => "x\n", "c/ansible.cfg" => "x\n")
bare = { "requirements" => "test-requirements.txt", "core" => false, "tox" => false, "changelog" => false, "pins" => false }
fail!("both languages: #{found(mixed)}") unless found(mixed) == [true, { "a b" => bare.merge("tox" => true), "c" => bare.merge("requirements" => "c/requirements.txt") }, []]
fail!("everything that is missing is named at once") unless missing({ "go.sum" => "x\n", "c/galaxy.yml" => "x\n" }).size == 7
hostile = { "a\n::add-mask::x/go.mod" => "module m\nrequire x v1\n", ".golangci.yml" => "x\n", ".pre-commit-config.yaml" => PINNED }
fail!("a hostile name passed for a command: #{missing(hostile)}") unless missing(hostile).size == 1

# ---- the Dockerfiles that hadolint reads
Dir.mktmpdir("dockerfiles-") do |dir|
  wanted = ["Dockerfile", "a/Dockerfile.debug", "a/b.Dockerfile", "c d/Containerfile"]
  (wanted + %w[a/Dockerfile.j2 Dockerfile.dockerignore testdata/Dockerfile x/vendor/Dockerfile MyDockerfile docs/Dockerfiles.md]).each do |file|
    FileUtils.mkdir_p(File.join(dir, File.dirname(file)))
    File.write(File.join(dir, file), "FROM scratch\n")
  end
  find = lambda do
    ok, out = bash("git add -A && #{step('Find the Dockerfiles')['run']}", { "GITHUB_OUTPUT" => File.join(dir, ".git/output") }, dir)
    fail!("find: #{out}") unless ok
    JSON.parse(File.readlines(File.join(dir, ".git/output")).last.split("=", 2).last)
  end
  system("git", "init", "-q", dir, exception: true)
  fail!("the Dockerfiles: #{find.call}") unless find.call.sort == wanted.sort
  FileUtils.rm_rf(Dir[File.join(dir, "*")])
  fail!("none is an empty list") unless find.call == []
end

# ---- the gate: what it takes it hands on, as the workflows it calls take it
GATE = load("reusable-gate.yml")
JOBS = GATE["jobs"]
own = inputs(GATE)
# The inputs of the called workflow that the gate decides itself, or leaves to the stages to come.
KEPT = { "screen" => %w[stage], "lint" => %w[stage must-have structure common-hooks latest-release latest-release-grace-days openssf],
         "lint-go" => %w[stage platforms vuln cross fuzz-seconds fuzz-seconds-scheduled], "lint-ansible" => %w[stage molecule integration collection requirements pins changelog tox] }.freeze
# Named otherwise in the gate, or given another value where the repository says better.
AS_FOUND = { "ansible-core" => "${{ !fromJSON(needs.screen.outputs.ansible)[matrix.collection].core && inputs.ansible-core || '' }}" }.freeze
handed = JOBS.slice(*KEPT.keys).flat_map do |id, job|
  called = inputs(load(File.basename(job["uses"])))
  prefix = { "lint-go" => "go-", "lint-ansible" => "ansible-" }.fetch(id, "")
  names = (called.keys - KEPT[id]).to_h { |name| [name, own.key?(prefix + name) ? prefix + name : name] }
  names.each do |name, mine|
    fail!("#{id}: the input #{name} is not handed on") unless job.dig("with", name) == AS_FOUND.fetch(mine, "${{ inputs.#{mine} }}")
    alike = [own[mine], called[name]].map { |input| AS_FOUND.key?(mine) ? input.except("description") : input }
    fail!("#{mine}: another input than #{name} of #{job['uses']}") unless alike.uniq.size == 1
  end
  names.values
end
fail!("the gate takes what nothing reads: #{own.keys - handed - ['one-job']}") unless (own.keys - handed - ["one-job"]).empty?
fail!("the gate may read and nothing more") unless GATE["permissions"] == { "contents" => "none" } && JOBS.values.all? { |job| [{ "contents" => "read" }, { "contents" => "none" }].include?(job["permissions"]) }
fail!("the verdict waits for every job") unless JOBS.dig("verdict", "needs").sort == (JOBS.keys - ["verdict"]).sort

# ---- the gate as GitHub would run it. `ends` says how a job ends that runs; every other one succeeds.
VERDICT = load("reusable-all-green.yml").dig("jobs", "verdict", "steps").first["run"]
def gate(languages, ends: {}, private: false, one_job: false)
  context = { "inputs" => { "one-job" => one_job, "ansible-core" => "2.0" }, "github" => { "event" => { "repository" => { "private" => private } } }, "needs" => {} }
  done = {}
  stages = {}
  calls = {}
  JOBS.each do |id, job|
    waits = Array(job["needs"])
    fail!("#{id} stands before a job it waits for") unless (waits - done.keys).empty?
    context["needs"] = done.slice(*waits)
    results = waits.map { |name| done[name]["result"] }
    asked = Expression.new(context, "success" => results.all?("success"), "failure" => results.include?("failure"))
    runs = asked.runs?(job["if"])
    done[id] = { "result" => runs ? ends.fetch(id, "success") : "skipped", "outputs" => runs && id == "screen" ? languages : {} }
    if runs && job.dig("strategy", "matrix")
      job.dig("strategy", "matrix").each do |key, list|
        calls[id] = asked.fill(list).to_h { |item| [item, job["with"].transform_values { |text| Expression.new(context.merge("matrix" => { key => item })).fill(text) }] }
      end
    end
    stages[id] = asked.fill(job.dig("with", "stage")) if runs && job.dig("with", "stage")
    next unless id == "verdict"
    env = { "RESULTS" => asked.fill(job.dig("with", "results")), "NOT_NEEDED" => asked.fill(job.dig("with", "not-needed")) }
    good, said = bash(VERDICT, env, ROOT)
    return [stages, good, said, calls]
  end
end

PARTS = { "a" => bare.merge("core" => true), "b/c" => WHOLE }.freeze
here = ->(go, ansible) { { "go" => go.to_s, "collections" => JSON.generate(ansible.keys), "ansible" => JSON.generate(ansible) } }
ALL, ONLY_GO, NONE = here.call(true, PARTS), here.call(true, {}), here.call(false, {})
START = { "screen" => "screen", "lint" => "lint" }.freeze
LINT = { "lint-go" => "lint", "lint-ansible" => "lint" }.freeze
together = { "screen" => "both" }
[
  ["both languages", [ALL], START.merge(LINT), true],
  ["one language", [ONLY_GO], START.merge("lint-go" => "lint"), true],
  ["no language", [NONE], START, true],
  ["a private repository", [ALL, { private: true }], together.merge(LINT), true],
  ["one job, as asked", [ONLY_GO, { one_job: true }], together.merge("lint-go" => "lint"), true],
  ["the screen fails", [ALL, { ends: { "screen" => "failure" } }], { "screen" => "screen" }, false],
  ["the screen runs out of time", [ALL, { ends: { "screen" => "cancelled" } }], { "screen" => "screen" }, false],
  ["both stages in one job fail", [ALL, { private: true, ends: { "screen" => "failure" } }], together, false],
  ["the lint fails", [ALL, { ends: { "lint" => "failure" } }], START, false],
  ["the lint runs out of time", [ALL, { ends: { "lint" => "cancelled" } }], START, false],
  ["one language fails and the other still reports", [ALL, { ends: { "lint-go" => "failure" } }], START.merge(LINT), false],
  ["the last language fails", [ALL, { ends: { "lint-ansible" => "failure" } }], START.merge(LINT), false],
  # A search that says nothing has not said that a language is not here.
  ["a search without an answer", [{ "collections" => "[]" }], START, false]
].each do |what, (languages, more), stages, good|
  ran, passed, said = gate(languages, **(more || {}))
  fail!("#{what}: #{ran} ran, and not #{stages}\n#{said}") unless ran == stages
  fail!("#{what}: the verdict was #{passed}\n#{said}") unless passed == good
end
# Each collection is linted with what was found in it.
calls = gate(ALL).last.fetch("lint-ansible")
fail!("the collections: #{calls.keys}") unless calls.keys == PARTS.keys
PARTS.each do |folder, parts|
  got = calls[folder].slice("collection", "requirements", "ansible-core", "pins", "changelog", "tox")
  want = parts.slice("requirements", "pins", "changelog", "tox").merge("collection" => folder, "ansible-core" => parts["core"] ? "" : "2.0")
  fail!("#{folder}: #{got}, and not #{want}") unless got == want
end
# A language that is here and did not run is named: that a job was skipped proves nothing.
_, _, said = gate(ALL, ends: { "lint" => "failure" })
LINT.each_key { |id| fail!("the verdict let #{id} off:\n#{said}") unless said.include?("::#{id} was skipped, and nothing said it is not needed.") }

# The gates run their linting alone where they are asked to, and everything where they are not.
{ "reusable-go.yml" => %w[modules lint], "reusable-ansible.yml" => %w[collection sanity] }.each do |file, linting|
  workflow = load(file)
  fail!("#{file}: a caller that says nothing gets the whole gate") unless inputs(workflow).dig("stage", "default") == "all"
  on = { "tox" => true, "molecule" => true, "integration" => true, "vuln" => true, "fuzz-seconds" => 30 }
  { "lint" => linting, "all" => workflow["jobs"].keys - ["fuzz-issues"] }.each do |stage, expected|
    results = {}
    workflow["jobs"].each do |id, job|
      waits = Array(job["needs"]).map { |name| results.fetch(name) }
      asked = Expression.new({ "inputs" => on.merge("stage" => stage), "needs" => {} }, "success" => waits.all?("success"))
      results[id] = asked.runs?(job["if"]) ? "success" : "skipped"
    end
    fail!("#{file}: #{stage}: #{results}") unless results.select { |_, result| result == "success" }.keys.sort == expected.sort
  end
end
puts "stages: ok"
