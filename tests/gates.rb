# The gates of templates/ci.yml. No check of the tiers is lost between the screen and the lint; the play of the lint
# gate finds each language by its own files and lints it with its role; and no gate opens before the one in front of
# it has passed. The play is run on small repositories, with a stand-in that notes each check in place of running it.
require "etc"
require "fileutils"
require "json"
require "open3"
require "tmpdir"
require "yaml"
require_relative "support/expression"

ROOT = File.expand_path("..", __dir__)
COLLECTION = ".github/ci-deployment/ansible_collections/get_sybers/ci_deployment"
def load(path) = YAML.safe_load_file(File.join(ROOT, path))
def workflow(name) = load(".github/workflows/reusable-#{name}.yml")
def inputs(workflow) = (workflow["on"] || workflow[true]).dig("workflow_call", "inputs")
def fail!(message) = raise(message)
def checkout?(step) = step["uses"].to_s.start_with?("actions/checkout@")

def bash(script, env, dir)
  out, status = Open3.capture2e(env, "bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", script, chdir: dir)
  [status.success?, out]
end

# ---- what the generator writes is what is there
Dir.mktmpdir("generated-") do |dir|
  FileUtils.cp_r(File.join(ROOT, ".github"), dir)
  out, status = Open3.capture2e("ruby", File.join(dir, ".github/scripts/gates.rb"))
  fail!("the generator fails: #{out}") unless status.success?
  out, status = Open3.capture2e("diff", "-r", File.join(ROOT, ".github"), File.join(dir, ".github"))
  fail!("a check was changed in its own workflow alone: run .github/scripts/gates.rb\n#{out}") unless status.success?
end

# ---- no check is lost: what the tiers and the gates of the languages lint with is in the screen or in a role
SCREEN = workflow("gate-screen")
SCREEN_JOB = SCREEN["jobs"].values.first
fail!("the screen is one job, and may only read") unless SCREEN["jobs"].size == 1 && SCREEN["permissions"] == {} && SCREEN_JOB["permissions"] == { "contents" => "read" }
STEPS = SCREEN_JOB["steps"]
def step(name) = STEPS.find { |item| item["name"] == name } || fail!("the screen has no step #{name}")
scripts = Dir[File.join(ROOT, COLLECTION, "roles/lint_*/files/*.sh")].to_h { |file| [file[%r{roles/(.*)}, 1], File.read(file, encoding: "UTF-8")] }
HOOKS = "Every hook over every file"
SETUP = ["Cache hook environments", "Install prek", HOOKS].freeze
# The play does these itself: it runs markdownlint-cli2 with the other hooks, reads each version from the hooks' file, and has
# a cache, a toolchain and a home of its own. The last three belong to the tests.
OTHERWISE = ["Require the markdownlint-cli2 hook in .pre-commit-config.yaml", "Markdown style", "Find the golangci-lint pin in .pre-commit-config.yaml",
             "Set up Go", "Set up Python", "Take up the modules and builds of an earlier run", "Cache pinned collections", "Cache tox-ansible environments",
             "Keep Ansible Galaxy out of reach", "The inputs agree", "Name each environment and its Python for the matrices",
             "Generate supported unit environments", "Generate supported integration environments"].freeze
linting = %w[lint docs latest-release openssf].flat_map { |name| workflow(name)["jobs"].values.flat_map { |job| Array(job["steps"]) } }
linting += [%w[go lint], %w[ansible collection], %w[ansible sanity], %w[container hadolint], %w[image-version version]].flat_map { |name, job| workflow(name).dig("jobs", job, "steps") }
# The sanity job installs the toolchain once more, without ansible-lint. The role has one toolchain for both.
linting.delete(workflow("ansible").dig("jobs", "sanity", "steps").find { |item| item["name"] == "Install toolchain" })
linting.reject { |item| checkout?(item) || OTHERWISE.include?(item["name"]) }.uniq { |item| [item["name"], item["run"]] }.each do |item|
  screened = STEPS.any? { |mine| mine["name"] == item["name"] && mine["run"] == item["run"] && mine["uses"] == item["uses"] }
  roles = item["run"] ? scripts.select { |_, text| text.include?("#{item['run'].rstrip}\n") }.keys : []
  fail!("#{item['name']} is in #{roles.size + (screened ? 1 : 0)} places: #{roles}") unless roles.size + (screened ? 1 : 0) == 1 || (SETUP.include?(item["name"]) && roles.size <= 1)
end

# All checks of the screen report, whichever failed, and each switch switches off its own.
def steps_run(failing: nil, given: {}, event: "pull_request")
  values = inputs(SCREEN).transform_values { |input| input["default"] }.merge(given)
  failed = false
  STEPS.select do |item|
    asked = Expression.new({ "inputs" => values, "github" => { "event_name" => event }, "steps" => { "repository" => { "outputs" => { "private" => "false" } } } }, "success" => !failed, "failure" => failed)
    runs = asked.runs?(item["if"])
    failed ||= runs && item["name"] == failing
    runs
  end.map { |item| item["name"] }
end
names = STEPS.map { |item| item["name"] }
fail!("a step of the screen runs never") unless steps_run == names
(names - ["Checkout"]).each { |name| fail!("after #{name} failed the others still report") unless steps_run(failing: name) == names }
{ { "structure" => false } => ["Must-have files"], { "common-hooks" => false } => ["The hooks that every repository runs are there"],
  { "latest-release" => false } => ["Every pin names the latest release", "Dependabot looks for the next one"] }.each do |given, gone|
  fail!("#{given}: #{names - steps_run(given: given)}") unless names - steps_run(given: given) == gone
end
fail!("a title is a pull request's") unless names - steps_run(event: "push") == ["Conventional Commit title"]
fail!("the whole history is what the search for secrets reads") unless STEPS.first.dig("with", "fetch-depth") == 0

OWN = load(".github/.pre-commit-config.yaml")["repos"].flat_map { |repo| repo["hooks"].map { |hook| hook["id"] } }.freeze
def screen_hooks(ids, left_out)
  Dir.mktmpdir("hooks-") do |dir|
    File.write(File.join(dir, ".pre-commit-config.yaml"), YAML.dump("repos" => ids.map { |id| { "repo" => "local", "hooks" => [{ "id" => id }] } }))
    ok, out = bash(step("Which hooks run here")["run"], step("Which hooks run here")["env"].merge("LEFT_OUT" => left_out, "GITHUB_OUTPUT" => File.join(dir, "output")), dir)
    fail!("which hooks: #{out}") unless ok
    ids - File.read(File.join(dir, "output")).strip.delete_prefix("skip=").split(",")
  end
end
EARLY = screen_hooks(OWN, "").freeze
fail!("the screen: #{EARLY}") unless EARLY.sort == step("Which hooks run here").dig("env", "EARLY").split(" ").sort && screen_hooks(%w[zizmor yamllint], "zizmor") == []

# ---- the play of the lint gate
LINT = workflow("gate-lint")
JOB = LINT["jobs"].fetch("lint")
PLAY = JOB["steps"].find { |item| item["id"] == "lint" }
fail!("all linting is one job, and may only read") unless LINT["jobs"].size == 1 && JOB["permissions"] == { "contents" => "read" } && LINT["permissions"] == { "contents" => "none" }
controller = JOB["steps"].find { |item| item.dig("with", "path") == "controller" }["with"]
fail!("the play is that of this very workflow, whoever calls it") unless controller["repository"] == "${{ job.workflow_repository }}" && controller["ref"] == "${{ job.workflow_sha }}" && controller["persist-credentials"] == false
fail!("the play must not find an ansible.cfg of the change") unless PLAY["working-directory"] == "lint" && PLAY["run"] == "ansible/bin/ansible-playbook -i localhost, get_sybers.ci_deployment.lint"
# Every input reaches the play, and every variable that a role reads is given to it.
given = PLAY["env"].select { |key, _| key.start_with?("LINT_", "CI_") }
inputs(LINT).each_key { |name| fail!("the input #{name} reaches nothing") unless given["LINT_#{name.upcase.tr('-', '_')}"] == "${{ inputs.#{name} }}" }
read = Dir[File.join(ROOT, COLLECTION, "roles/lint_*/{defaults,vars}/main.yml")].flat_map { |file| File.read(file).scan(/env', '((?:LINT|CI)_\w+)'/).flatten }.uniq
fail!("read and not given, or given and not read: #{read.sort}, #{(given.keys + JOB['env'].keys).sort}") unless read.sort == (given.keys + JOB["env"].keys).sort
# An input means here what it means in the tier or the gate it is from. The default of skip-hooks is another: Markdown is one of the hooks.
%w[lint docs].each do |tier|
  (inputs(workflow(tier)).keys & inputs(LINT).keys - ["skip-hooks"]).each { |name| fail!("the input #{name} is another than that of its tier") unless inputs(LINT)[name] == inputs(workflow(tier))[name] }
end
{ "go-vet-flags" => %w[go vet-flags], "go-tags" => %w[go tags], "go-get-accessors" => %w[go get-accessors], "ansible-core" => %w[ansible ansible-core], "ansible-python" => %w[ansible python] }.each do |mine, (gate, name)|
  fail!("the input #{mine} has another type or default than that of its gate") unless inputs(LINT)[mine].slice("type", "default") == inputs(workflow(gate))[name].slice("type", "default")
end

# Runs the play. Returns [passed, { unit => { check => its folder, script and environment } }, the files that are missing, output].
KEPT = %w[SKIP PATH HOME CORE REQUIREMENTS COLLECTION TOX_ENV DOCKERFILES EVENT VERSION_ARG TAGS VET_FLAGS GET_ACCESSORS MODULE FILE_BUDGET REV GH_TOKEN LYCHEE_VERSION GITHUB_WORKSPACE].freeze
NOTE = <<~'SH'.sub("KEPT", KEPT.join(" ")).freeze
  #!/usr/bin/env bash
  set -euo pipefail
  script="${2##*/roles/}"
  here="$(for name in KEPT; do if [[ -v "$name" ]]; then jq -n --arg name "$name" --arg value "${!name}" '{($name): $value}'; fi; done | jq -cs add)"
  jq -cn --arg name "${1##*/}" --arg script "$script" --arg at "$PWD" --argjson env "$here" '{name: $name, script: $script, at: $at, env: $env}' > "$NOTES/${1##*/}"
  if [[ "$script" == lint_ansible/files/sanity-environments.sh ]]; then echo "envlist=${ENVIRONMENTS:-[{\"name\": \"sanity-py3.13-2.21\"\}, {\"name\": \"sanity-py3.12-2.19\"\}]}" > "$GITHUB_OUTPUT"; fi
  [[ " ${FAILING:-} " != *" $script "* ]]
SH
def lint(files, env = {})
  Dir.mktmpdir("lint-") do |dir|
    source, work, notes, runner = %w[source work notes note.sh].map { |name| File.join(dir, name) }
    FileUtils.mkdir_p([source, work, notes])
    File.write(runner, NOTE)
    File.chmod(0o755, runner)
    files.each do |path, text|
      FileUtils.mkdir_p(File.join(source, File.dirname(path)))
      File.write(File.join(source, path), text)
    end
    system("git", "init", "-q", source, exception: true)
    system("git", "-C", source, "add", "-A", exception: true)
    fixed = PLAY["env"].select { |key, _| key.start_with?("ANSIBLE_") }.merge("ANSIBLE_HOME" => File.join(dir, "home"), "ANSIBLE_COLLECTIONS_PATH" => File.join(ROOT, ".github/ci-deployment"))
    defaults = inputs(LINT).to_h { |name, input| ["LINT_#{name.upcase.tr('-', '_')}", input["default"].to_s] }
    out, status = Open3.capture2e({ "LANG" => "C.UTF-8" }.merge(fixed, defaults, { "CI_SOURCE" => source, "CI_WORK" => work, "CI_GITHUB_TOKEN" => "secret", "GH_TOKEN" => nil, "GITHUB_EVENT_NAME" => "push", "NOTES" => notes, "LINT_ANSIBLE_PYTHON" => "3" }, env),
                                  "ansible-playbook", "-i", "localhost,", "get_sybers.ci_deployment.lint", "-e", "lint_unit_runner=#{runner}", chdir: work)
    ran = Hash.new { |all, unit| all[unit] = {} }
    Dir[File.join(notes, "*")].each do |file|
      note = JSON.parse(File.read(file))
      unit, check = note["name"].split(" ", 2)
      note["at"] = note["at"].sub(%r{\A#{File.realpath(work)}/}, "").sub(%r{\A(units|tools)/[^/]+/?}, "")
      note["env"].transform_values! { |value| value.gsub(File.realpath(work), "WORK").gsub(work, "WORK") }
      ran[unit.gsub("__", "/").delete_prefix("lint_")][check] = note.except("name")
    end
    missing = Dir[File.join(work, "reports/*.failed")].flat_map { |file| File.readlines(file) }.map { |line| line[/\A::error title=(?:Go|Ansible)::(?:Go|Ansible) is here, and (.+?) is missing\. \S/, 1] || fail!("not a missing file: #{line}") }
    [status.success?, ran, missing.sort, out]
  end
end

PINS = { "https://github.com/golangci/golangci-lint" => "v2.16.0", "https://github.com/ansible/ansible-lint" => "v26.11.1" }.freeze
hooks_file = ->(pins = PINS) { YAML.dump("repos" => [{ "repo" => "local", "hooks" => OWN.map { |id| { "id" => id } } }] + pins.map { |repo, rev| { "repo" => repo, "rev" => rev, "hooks" => [] } }) }
BARE = { "README.md" => "x\n", ".github/.pre-commit-config.yaml" => hooks_file.call }.freeze
GO = { "go.mod" => "module m\n\nrequire example.com/x v1.0.0\n", "go.sum" => "x\n", ".golangci.yml" => "x\n" }.freeze
ANSIBLE = %w[ansible.cfg galaxy.yml requirements.yml test-requirements.txt tox-ansible.ini changelogs/config.yaml scripts/check_pins.py].to_h { |file| [file, "x\n"] }.freeze
under = ->(folder, files) { files.to_h { |path, text| ["#{folder}/#{path}", text] } }
elsewhere = %w[testdata vendor third_party a/node_modules].map { |folder| under.call("#{folder}/x", GO.merge(ANSIBLE, "Dockerfile" => "FROM scratch\n")) }.reduce(:merge)

COMMON = %w[hooks links spelling comments].freeze
GO_CHECKS = ["structure", "gofmt", "go vet", "go mod tidy", "golangci-lint"].freeze
COLLECTION_CHECKS = ["toolchain", "collections", "ansible-lint", "build"].freeze
WHOLE = (COLLECTION_CHECKS + ["pins", "changelog", "sanity environments", "sanity collections", "sanity-py3.13-2.21", "sanity-py3.12-2.19"]).sort.freeze
units = ->(ran) { ran.select { |unit, _| unit.include?("/") }.transform_values { |checks| checks.keys.sort } }
MIXED = BARE.merge(elsewhere, GO, under.call("tools/x", GO.except(".golangci.yml", "go.sum").merge("go.mod" => "module x\n")), under.call("a", ANSIBLE.except("ansible.cfg")),
                   under.call("b", { "galaxy.yml" => "x\n", "requirements.yml" => "x\n", "requirements.txt" => "ansible-core==2.21.7\n" }), "ansible.cfg" => "x\n",
                   "Dockerfile" => "FROM scratch\n", "c/x.Dockerfile" => "x\n", "c/Dockerfile.j2" => "x\n", "Dockerfile.dockerignore" => "x\n").freeze

# Each case is a run of the play, and they are run side by side.
CASES = {
  nothing: [BARE.merge(elsewhere)],
  mixed: [MIXED, { "LINT_GO_TAGS" => "slow", "LINT_VERSION_ARG" => "V" }],
  switched_off: [BARE, { "LINT_LINKS" => "false", "LINT_SPELLING" => "false", "LINT_COMMENT_BUDGET" => "0", "LINT_MARKDOWN" => "false", "LINT_SKIP_HOOKS" => "yamllint,mine" }],
  half: [BARE.merge("x/go.mod" => "module x\n\nrequire (\n\ty v1\n)\n", "c/galaxy.yml" => "x\n")],
  only_settings: [BARE.merge("ansible.cfg" => "x\n", "go.sum" => "x\n", ".golangci.yml" => "x\n")],
  settings_above: [BARE.merge("a/.golangci.toml" => "x\n", "a/b/go.mod" => "module b\n", "ab/go.mod" => "module ab\n")],
  settings_of_github: [BARE.merge(".github/.golangci.yml" => "x\n", "a/b/go.mod" => "module b\n")],
  check_fails: [BARE.merge(GO, "Dockerfile" => "x\n"), { "FAILING" => "lint_go/files/gofmt.sh lint_common/files/links.sh" }],
  toolchain_fails: [BARE.merge(ANSIBLE), { "FAILING" => "lint_ansible/files/install-toolchain.sh" }],
  install_fails: [BARE.merge(GO, "Dockerfile" => "x\n"), { "FAILING" => "lint_go/files/install-golangci-lint.sh" }],
  no_versions: [{ "README.md" => "x\n", ".pre-commit-config.yaml" => hooks_file.call({}) }.merge(GO, ANSIBLE)],
  no_sanity: [BARE.merge(ANSIBLE), { "ENVIRONMENTS" => "[]" }],
  odd_folder: [BARE.merge("a\n::add-mask::x/go.mod" => "module m\n")]
}.freeze
queue = Queue.new
CASES.each_key { |name| queue << name }
queue.close
results = {}
Array.new([Etc.nprocessors, 4].min) { Thread.new { while (name = queue.pop) do results[name] = lint(*CASES[name]) end } }.each(&:join)
check = lambda do |name, passes, expected, missing = []|
  ok, ran, gone, out = results.fetch(name)
  fail!("#{name}: passed: #{ok}\n#{out}") unless ok == passes
  fail!("#{name}: #{units.call(ran)}, and not #{expected}\n#{out}") unless units.call(ran) == expected.transform_values(&:sort)
  fail!("#{name}: missing: #{gone}, and not #{missing}") unless gone == missing
  ran
end

everywhere = { "common/." => COMMON }
ran = check.call(:nothing, true, everywhere)
fail!("only what is here is installed: #{ran.keys}") unless ran.keys.sort == ["common", "common/."] && ran["common"].keys.sort == %w[lychee prek scc typos]
skipped = ->(ran_) { ran_["common/."]["hooks"]["env"]["SKIP"].split(",").sort }
fail!("a hook runs in one gate, and the screen has run its own: #{skipped.call(ran)}") unless skipped.call(ran) == (EARLY + %w[gitleaks no-commit-to-branch]).sort
fail!("the tools have their versions") unless ran["common"]["lychee"]["env"]["LYCHEE_VERSION"] == workflow("docs").dig("env", "LYCHEE_VERSION")

ran = check.call(:mixed, true, everywhere.merge("go/." => GO_CHECKS, "go/tools/x" => GO_CHECKS, "ansible/a" => WHOLE, "ansible/b" => COLLECTION_CHECKS, "container/." => ["hadolint", "image version"]))
fail!("a language that is here runs its linter itself: #{skipped.call(ran)}") unless skipped.call(ran) == (EARLY + %w[gitleaks no-commit-to-branch ansible-lint golangci-lint-config-verify]).sort
go = ran["go/tools/x"]["golangci-lint"]
fail!("Go is linted in the module's folder with what the caller asked for: #{go}") unless go["at"] == "checkout/tools/x" && go["env"].slice("MODULE", "TAGS", "GET_ACCESSORS") == { "MODULE" => "tools/x", "TAGS" => "slow", "GET_ACCESSORS" => "false" }
fail!("gofmt comes from the module's toolchain") unless go["env"]["PATH"].match?(%r{\A/[^:]*/bin:})
installed = ran["go"]["golangci-lint"]
fail!("golangci-lint is the version of the hooks' file: #{installed}") unless installed["env"].slice("REV", "GH_TOKEN") == { "REV" => "v2.16.0", "GH_TOKEN" => "secret" }
holders = ran.flat_map { |unit, checks| checks.select { |_, note| note["env"].key?("GH_TOKEN") }.keys.map { |name| [unit, name] } }
fail!("the token is for one step: #{holders}") unless holders == [["go", "golangci-lint"]]
whole, bare = %w[ansible/a ansible/b].map { |unit| ran[unit]["toolchain"]["env"] }
fail!("each collection has its own toolchain: #{whole}, #{bare}") unless
  whole.slice("CORE", "REQUIREMENTS", "COLLECTION") == { "CORE" => "2.21.5", "REQUIREMENTS" => "a/test-requirements.txt", "COLLECTION" => "a" } &&
  bare.slice("CORE", "REQUIREMENTS", "COLLECTION") == { "CORE" => "", "REQUIREMENTS" => "b/requirements.txt", "COLLECTION" => "b" }
fail!("each collection has a home and a Python of its own") unless whole["HOME"] != bare["HOME"] && [whole, bare].all? { |env| env["HOME"].start_with?("WORK/units/") && env["PATH"].match?(%r{\AWORK/units/[^:]+/venv/bin:}) }
fail!("ansible-lint reads the whole repository, and sanity the collection") unless ran["ansible/a"]["ansible-lint"]["at"] == "checkout" && ran["ansible/a"]["sanity-py3.13-2.21"].then { |note| note["at"] == "checkout/a" && note["env"]["TOX_ENV"] == "sanity-py3.13-2.21" }
fail!("the Dockerfiles: #{ran['container/.']['hadolint']['env']}") unless JSON.parse(ran["container/."]["hadolint"]["env"]["DOCKERFILES"]).sort == %w[Dockerfile c/x.Dockerfile]
fail!("every unit has a copy of its own") unless ran.select { |unit, _| unit.include?("/") }.map { |_, checks| checks.values.map { |note| note["env"]["GITHUB_WORKSPACE"] }.uniq }.flatten.uniq.size == 6

ran = check.call(:switched_off, true, { "common/." => %w[hooks] })
fail!("what is switched off is not installed either: #{ran['common'].keys}") unless ran["common"].keys == %w[prek]
fail!("what the caller leaves out: #{skipped.call(ran)}") unless skipped.call(ran) == (EARLY + %w[gitleaks yamllint markdownlint-cli2]).sort

check.call(:half, false, everywhere, ["c/ansible.cfg", "c/requirements.yml", "c/test-requirements.txt", "x/.golangci.yml", "x/go.sum"])
check.call(:only_settings, false, everywhere, ["galaxy.yml", "go.mod", "requirements.yml", "test-requirements.txt"])
check.call(:settings_above, false, everywhere.merge("go/a/b" => GO_CHECKS), ["ab/.golangci.yml"])
check.call(:settings_of_github, true, everywhere.merge("go/a/b" => GO_CHECKS))

check.call(:check_fails, false, everywhere.merge("go/." => GO_CHECKS, "container/." => %w[hadolint]))
out = results[:check_fails].last
fail!("what failed is named:\n#{out}") unless out.include?("1 check(s) failed: gofmt.") && out.include?("1 check(s) failed: links.")
check.call(:toolchain_fails, false, everywhere.merge("ansible/." => %w[toolchain]))
check.call(:install_fails, false, everywhere.merge("container/." => %w[hadolint]))
check.call(:no_versions, false, everywhere)
fail!("both versions are asked for") unless PINS.keys.all? { |repo| results[:no_versions].last.gsub(/\s+/, " ").include?("has to pin #{repo}") }
check.call(:no_sanity, false, everywhere.merge("ansible/." => WHOLE.reject { |name| name.start_with?("sanity-") }))
check.call(:odd_folder, false, {})
fail!("a hostile name passed for a command") if results[:odd_folder].last.lines.any? { |line| line.strip.start_with?("::") }

# One check: its log says how it ended, and nothing of the controller's reaches it.
Dir.mktmpdir("check-") do |dir|
  runner = File.join(ROOT, COLLECTION, "roles/lint_unit/files/check.sh")
  { "echo \"${CI_GITHUB_TOKEN-none} ${ANSIBLE_HOME-none} $KEPT\"" => ["passed", "none none here\n", 0], "echo out; echo err >&2; false | true; exit 1" => ["failed", "out\nerr\n", 1] }.each do |text, (ending, said, code)|
    File.write(File.join(dir, "script.sh"), text)
    _, status = Open3.capture2e({ "CI_GITHUB_TOKEN" => "secret", "ANSIBLE_HOME" => "x", "KEPT" => "here" }, runner, File.join(dir, "a log"), File.join(dir, "script.sh"))
    log = File.join(dir, "a log.#{ending}")
    fail!("#{text}: #{Dir.children(dir)}, #{status.exitstatus}") unless status.exitstatus == (code.zero? ? 0 : 1) && File.exist?(log) && File.read(log) == said && !File.exist?(File.join(dir, "a log"))
    File.delete(log)
  end
  # What each said is shown: the failed ones last, and in the open, where GitHub reads their annotations.
  FileUtils.mkdir_p(File.join(dir, "reports"))
  File.write(File.join(dir, "reports/lint_go__tools__x gofmt.failed"), "::error::gofmt needed\n")
  File.write(File.join(dir, "reports/lint_common__. links.passed"), "fine\n")
  report = JOB["steps"].find { |item| item["name"] == "What each check said" }
  ok, out = bash(report["run"], { "CI_WORK" => dir, "GITHUB_STEP_SUMMARY" => File.join(dir, "summary") }, dir)
  fail!("the report: #{out}") unless ok && report["if"] == "${{ !cancelled() }}" && out == "::group::passed: common/. links\nfine\n::endgroup::\n\n==== failed: go/tools/x gofmt\n::error::gofmt needed\n"
  fail!("the summary: #{File.read(File.join(dir, 'summary'))}") unless File.read(File.join(dir, "summary")).lines.drop(2).map(&:chomp) == ["| go/tools/x gofmt | failed |", "| common/. links | passed |"]
end

# A new language is a role and a row: every role of a language has its row, and both task files.
rows = load("#{COLLECTION}/roles/lint_find/vars/main.yml")["lint_find_languages"].map { |row| row["role"] }
there = Dir[File.join(ROOT, COLLECTION, "roles/lint_*")].map { |dir| File.basename(dir) } - %w[lint_find lint_unit]
fail!("roles without a row, or rows without a role: #{rows}, #{there}") unless rows.sort == there.sort
there.product(%w[install main]).each { |role, file| fail!("#{role} has no #{file}.yml") unless File.exist?(File.join(ROOT, COLLECTION, "roles/#{role}/tasks/#{file}.yml")) }

# ---- the caller: a workflow is the gate for the next, and only the caller knows the order
CALLER = load("templates/ci.yml")["jobs"]
CHAIN = { "screen" => [], "lint" => %w[screen] }.freeze
fail!("ci.yml: the order") unless CALLER.except("all_green").transform_values { |job| Array(job["needs"]) } == CHAIN
CALLER.except("all_green").each { |id, job| fail!("#{id}: one job is one gate, with no condition of its own") unless (job.keys - %w[needs uses permissions with]).empty? && job["uses"].include?("/reusable-gate-#{id}.yml@") }
CHAIN.each_key { |id| fail!("the gate #{id} calls another workflow") if workflow("gate-#{id}")["jobs"].values.any? { |job| job.key?("uses") } }
green = CALLER.fetch("all_green")
fail!("all_green waits for every gate, always") unless green["needs"].sort == CHAIN.keys.sort && green["if"] == "${{ always() }}" && green["name"] == "all_green" && green["permissions"] == { "contents" => "none" }
def ends(jobs, broken = {})
  jobs.each_with_object({}) do |(id, job), done|
    before = Array(job["needs"]).map { |name| done.fetch(name) }
    runs = Expression.new({}, "success" => before.all?("success"), "failure" => before.include?("failure")).runs?(job["if"])
    done[id] = runs ? broken.fetch(id, "success") : "skipped"
  end
end
passes = ->(done) { bash(green["steps"].first["run"], { "RESULTS" => done.except("all_green").values.join(" ") }, ROOT).first }
fail!("every gate opens when all pass") unless ends(CALLER).values.uniq == ["success"] && passes.call(ends(CALLER))
%w[failure cancelled].each do |ending|
  fail!("the screen ends in #{ending}, and the lint starts") unless ends(CALLER, "screen" => ending)["lint"] == "skipped"
  CHAIN.each_key { |id| fail!("#{id} ends in #{ending}, and all_green passes") if passes.call(ends(CALLER, id => ending)) }
end
own = load(".github/workflows/ci.yml")["jobs"]
fail!("BalrogsGate goes through the same gates in the same order") unless own.dig("gate-lint", "needs").include?("gate-screen") && CHAIN.keys.all? { |id| own.dig("gate-#{id}", "uses") == "./.github/workflows/reusable-gate-#{id}.yml" }
puts "gates: ok"
