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
COLLECTION = "ansible_collections/get_sybers/lint"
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
  %w[.github ansible_collections].each { |folder| FileUtils.cp_r(File.join(ROOT, folder), dir) }
  out, status = Open3.capture2e("ruby", File.join(dir, ".github/scripts/gates.rb"))
  fail!("the generator fails: #{out}") unless status.success?
  out, status = Open3.capture2e("diff", "-r", File.join(ROOT, ".github"), File.join(dir, ".github"))
  more, same = Open3.capture2e("diff", "-r", File.join(ROOT, "ansible_collections"), File.join(dir, "ansible_collections"))
  out += more
  status = same if status.success?
  fail!("a check was changed in its own workflow alone: run .github/scripts/gates.rb\n#{out}") unless status.success?
end

# ---- no check is lost: what the tiers and the gates of the languages lint with is in the screen or in a role
SCREEN = workflow("gate-screen")
SCREEN_JOB = SCREEN["jobs"].values.first
fail!("the screen is one job, and may only read") unless SCREEN["jobs"].size == 1 && SCREEN["permissions"] == {} && SCREEN_JOB["permissions"] == { "contents" => "read" }
STEPS = SCREEN_JOB["steps"]
def step(name) = STEPS.find { |item| item["name"] == name } || fail!("the screen has no step #{name}")
ROLES = File.join(ROOT, COLLECTION, "roles")
scripts = Dir[File.join(ROLES, "lint_*/files/*.sh")].to_h { |file| [file[%r{roles/(.*)}, 1], File.read(file, encoding: "UTF-8")] }
# The checks of the tables, each as the text of its row: a flag is held against it by name.
ROWS = %w[common go ansible container].to_h do |language|
  text = File.read(File.join(ROLES, "lint_#{language}/vars/main.yml"), encoding: "UTF-8")
  text += File.read(File.join(ROLES, "lint_go/templates/tag-checks.yml.j2"), encoding: "UTF-8") if language == "go"
  [language, text.scan(/^ *(?:- )?name: (.+)\n((?:(?! *(?:- )?name: ).*\n)+)/).to_h { |name, row| [name, row] }]
end
# The names of the sanity environments are no check: a task of its own asks for them.
ROWS["ansible"]["sanity environments"] = File.read(File.join(ROLES, "lint_ansible/tasks/sanity.yml"), encoding: "UTF-8")
HOOKS = "Every hook over every file"
SETUP = ["Cache hook environments", "Install prek", HOOKS].freeze
# The play does these itself: it runs markdownlint-cli2 with the other hooks, reads each version from the hooks' file, has a
# cache of its own, and installs with modules what tool-pins.yml and the hooks' file pin. The last three belong to the tests.
OTHERWISE = ["Require the markdownlint-cli2 hook in .pre-commit-config.yaml", "Markdown style", "Find the golangci-lint pin in .pre-commit-config.yaml",
             "Set up Go", "Set up Python", "Take up the modules and builds of an earlier run", "Cache pinned collections", "Cache tox-ansible environments",
             "Install lychee (checksum pinned)", "Install typos (checksum pinned)", "Install scc (checksum pinned)", "Install hadolint (checksum pinned)",
             "Install golangci-lint from its release", "Install toolchain", "Install pinned collections", "Give them to the environment",
             "Keep Ansible Galaxy out of reach", "The inputs agree", "Name each environment and its Python for the matrices",
             "Generate supported unit environments", "Generate supported integration environments"].freeze
# A step that is a command: the rows that run it. What each command of the step is told, its rows are told as well.
AS_ROWS = {
  "Every hook over every file" => ["common", ["hooks"]],
  "Relative links and anchors" => ["common", ["links"]],
  "Count comment and code lines" => ["common", ["comment lines"]],
  "Spelling in documentation" => ["common", ["spelling"]],
  "gofmt" => ["go", ["gofmt"]],
  "go vet" => ["go", ["go vet"]],
  "go mod tidy" => ["go", ["go mod tidy"]],
  "golangci-lint (.golangci.yml, config verified)" => ["go", ["golangci-lint settings", "golangci-lint", "{{ ('golangci-lint with ' ~ tags) | ansible.builtin.to_json }}"]],
  "ansible-lint (production profile)" => ["ansible", ["ansible-lint"]],
  "Pin discipline" => ["ansible", ["pins"]],
  "Changelog fragments" => ["ansible", ["changelog"]],
  "Build artifact" => ["ansible", ["build"]],
  "Generate supported sanity environments" => ["ansible", ["sanity environments"]],
  "Run tox-ansible sanity environment" => ["ansible", ["sanity"]],
  "Lint the Dockerfile of every image" => ["container", ["hadolint"]]
}.freeze
linting = %w[lint docs latest-release openssf].flat_map { |name| workflow(name)["jobs"].values.flat_map { |job| Array(job["steps"]) } }
linting += [%w[go lint], %w[ansible collection], %w[ansible sanity], %w[container hadolint], %w[image-version version]].flat_map { |name, job| workflow(name).dig("jobs", job, "steps") }
missed = AS_ROWS.keys - linting.map { |item| item["name"] }
fail!("no workflow has these steps any more: #{missed}") unless missed.empty?
linting.reject { |item| checkout?(item) || OTHERWISE.include?(item["name"]) }.uniq { |item| [item["name"], item["run"]] }.each do |item|
  screened = STEPS.any? { |mine| mine["name"] == item["name"] && mine["run"] == item["run"] && mine["uses"] == item["uses"] }
  copies = item["run"] ? scripts.select { |_, text| text.include?("#{item['run'].rstrip}\n") }.keys : []
  language, names = AS_ROWS[item["name"]]
  if names
    rows = names.map { |name| ROWS.fetch(language)[name] || fail!("lint_#{language} has no check #{name}") }.join
    # The settings of golangci-lint are put together at run time, and the case settings_of_github reads them.
    told = item["run"].sub("set -euo pipefail\n", "").scan(/(?<=[\s(])--?[a-z][\w-]+(?=[\s)]|$)/).uniq - (language == "go" ? %w[--config] : [])
    lost = told.reject { |flag| rows.include?("'#{flag}'") }
    fail!("#{item['name']} is told #{lost}, and lint_#{language} does not") unless lost.empty?
  elsif screened || SETUP.include?(item["name"])
    fail!("#{item['name']} is in the screen and in #{copies}") unless copies.empty?
  else
    # The step that counts comment lines also reads them: the count is a row, and the reading is the script.
    fail!("#{item['name']} is in #{copies.size} scripts: #{copies}") unless copies.size == 1
    fail!("no row runs #{copies}") unless ROWS.values.flat_map(&:values).join.include?("lint_unit_given ~ '/#{File.basename(copies.first)}'")
  end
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
PROJECT = "."
fail!("the play has a project of its own, and finds no ansible.cfg of the change") unless PLAY["working-directory"] == "controller" && PLAY["run"].end_with?("\n\"$CI_WORK/ansible/bin/ansible-playbook\" get_sybers.lint.lint_repository\n")
Dir.mktmpdir("stop-") do |dir|
  FileUtils.mkdir_p(File.join(dir, "ansible/bin"))
  File.write(File.join(dir, "ansible/bin/ansible-playbook"), "#!/bin/sh\necho ::add-mask::x\nexit 3\n", perm: 0o755)
  ok, out = bash(PLAY["run"], { "CI_WORK" => dir }, dir)
  token = out[/\A::stop-commands::([0-9a-f-]{36})$/, 1]
  fail!("what the play says is no command, and its failure counts: #{out}") unless !ok && token && out.lines.map(&:chomp) == ["::stop-commands::#{token}", "::add-mask::x", "::#{token}::"]
end
# Every input reaches the play, and every variable that a role reads is given to it.
given = PLAY["env"].select { |key, _| key.start_with?("LINT_", "CI_") }
inputs(LINT).each_key { |name| fail!("the input #{name} reaches nothing") unless given["LINT_#{name.upcase.tr('-', '_')}"] == "${{ inputs.#{name} }}" }
read = Dir[File.join(ROOT, PROJECT, "inventory/group_vars/all/*.yml")].flat_map { |file| File.read(file).scan(/env', '((?:LINT|CI)_\w+)'/).flatten }.uniq
fail!("read and not given, or given and not read: #{read.sort}, #{(given.keys + JOB['env'].keys).sort}") unless read.sort == (given.keys + JOB["env"].keys).sort
# An input means here what it means in the tier or the gate it is from. The default of skip-hooks is another: Markdown is one of the hooks.
%w[lint docs].each do |tier|
  (inputs(workflow(tier)).keys & inputs(LINT).keys - ["skip-hooks"]).each { |name| fail!("the input #{name} is another than that of its tier") unless inputs(LINT)[name] == inputs(workflow(tier))[name] }
end
{ "go-vet-flags" => %w[go vet-flags], "go-tags" => %w[go tags], "go-get-accessors" => %w[go get-accessors], "ansible-core" => %w[ansible ansible-core], "ansible-python" => %w[ansible python] }.each do |mine, (gate, name)|
  fail!("the input #{mine} has another type or default than that of its gate") unless inputs(LINT)[mine].slice("type", "default") == inputs(workflow(gate))[name].slice("type", "default")
end

# Every task has the right account. Root makes the account that lints, and does nothing else. What a repository brings along
# runs as that account and in its surroundings. The user of the run is left with what is held to a checksum, and with Git.
def flat(tasks, above = {})
  tasks.flat_map do |task|
    here = above.merge(task.slice("become", "become_user"))
    inner = %w[block rescue always].flat_map { |part| task[part] || [] }
    inner.empty? ? [task.merge(here)] : flat(inner, here)
  end
end
tasks = Dir[File.join(ROLES, "lint_*/tasks/*.yml")].flat_map { |file| flat(YAML.safe_load_file(file)) }
root, others = tasks.partition { |task| task["become"] && !task.key?("become_user") }
fail!("as root: #{root.map { |task| task['name'] }}") unless root.map { |task| task["name"] } == ["Make the group", "Make the account, which nobody can log in to", "Look whose the folder of the account is", "Hand it over", "Make the folder of the account"].map { |name| "account | #{name}" }
lints, runner = others.partition { |task| task["become"] }
lints.each { |task| fail!("#{task['name']}: the account, or its surroundings") unless task["become_user"] == "{{ lint_unit_account }}" && task["environment"].to_s.match?(/\A{{ lint_(unit|ansible)_surroundings( \||\s*}})/) }
runs = runner.select { |task| task.keys.intersect?(%w[command shell script raw pip git].map { |name| "ansible.builtin.#{name}" }) }.map { |task| task["name"] }
fail!("as the user of the run: #{runs}") unless runs.sort == ["install | Ask who built the release", "install | Install prek, held to its checksums", "list | Read the commit from git",
                                                               "list | Read the tracked files from git", "place | Copy the repository of the checkout"]
settings = File.read(File.join(ROOT, PROJECT, "ansible.cfg"))
fail!("ansible-galaxy installs into the first path, and there it would be linted as ours") unless settings.match?(%r{^collections_path = \.ansible/collections:\.:})
fail!("nothing changes its account by default") unless settings.match?(/^become = false$/) && settings.match?(/^become_ask_pass = false$/) && settings.match?(/^pipelining = true$/)
fail!("the account cannot enter the home of the runner") unless JOB["env"]["CI_WORK"] == "/var/tmp/balrogsgate-lint"
cached = JOB["steps"].find { |item| item["uses"].to_s.start_with?("actions/cache@") }.dig("with", "path").split
fail!("the cache is the account's: #{cached}") unless cached.any? && cached.all? { |path| path.start_with?("#{JOB['env']['CI_WORK']}/account/cache/") }

# Runs the play, with a stand-in in place of every linter and without what installs them: the scenarios of the roles do that.
# They also run as the accounts of the machine; here nothing changes its account, and no account is made.
# Returns [passed, { unit => { check => how it ended, its arguments, folder and environment } }, the files that are missing, output].
KEPT = %w[SKIP PATH HOME EVENT VERSION_ARG GET_ACCESSORS MODULE FILE_BUDGET GITHUB_WORKSPACE].freeze
NOTE = <<~'SH'.sub("KEPT", KEPT.join(" ")).freeze
  #!/usr/bin/env bash
  # Notes what it was run with on its second output: the first one is what a linter says.
  set -euo pipefail
  here="$(for name in KEPT; do if [[ -v "$name" ]]; then jq -n --arg name "$name" --arg value "${!name}" '{($name): $value}'; fi; done | jq -cs add)"
  secrets="$(env | grep -c 'a-secret' || true)"
  jq -cn --arg at "$PWD" --argjson env "$here" --arg secrets "$secrets" '{argv: $ARGS.positional, at: $at, secrets: $secrets, env: $env}' --args -- "$@" >&2
  if [[ " $* " == *" --gh-matrix "* ]]; then echo "envlist=${ENVIRONMENTS:-[{\"name\": \"sanity-py3.13-2.21\"\}, {\"name\": \"sanity-py3.12-2.19\"\}]}" > "$GITHUB_OUTPUT"; fi
  if [[ " ${TALKING:-} " == *" ${1##*/} "* ]]; then echo "it says something"; fi
  [[ " ${FAILING:-} " != *" ${1##*/} "* ]]
SH
ME = { "ansible_become" => false, "lint_unit_account" => Etc.getpwuid.name, "lint_unit_account_group" => Etc.getgrgid(Process.gid).name }.freeze
COMMAND = load("#{COLLECTION}/roles/lint_unit/defaults/main.yml")["lint_unit_command"].freeze
def lint(files, env = {}, *flags)
  Dir.mktmpdir("lint-") do |dir|
    source, work, runner = %w[source work note.sh].map { |name| File.join(dir, name) }
    FileUtils.mkdir_p(source)
    File.write(runner, NOTE, perm: 0o755)
    files.each do |path, text|
      FileUtils.mkdir_p(File.join(source, File.dirname(path)))
      File.write(File.join(source, path), text)
    end
    git = ["git", "-C", source, "-c", "user.name=t", "-c", "user.email=t@example.invalid", "-c", "commit.gpgsign=false"]
    system("git", "init", "-q", source, exception: true)
    system(*git, "add", "-A", exception: true)
    system(*git, "commit", "-q", "-m", "x", exception: true)
    defaults = inputs(LINT).to_h { |name, input| ["LINT_#{name.upcase.tr('-', '_')}", input["default"].to_s] }
    out, status = Open3.capture2e({ "LANG" => "C.UTF-8", "ANSIBLE_HOME" => File.join(dir, "home"), "GOTOOLCHAIN" => "local" }.merge(defaults, { "CI_SOURCE" => source, "CI_WORK" => work, "CI_GITHUB_TOKEN" => "a-secret", "GH_TOKEN" => nil, "GITHUB_EVENT_NAME" => "push", "LINT_ANSIBLE_PYTHON" => "3" }, env),
                                  "ansible-playbook", "get_sybers.lint.lint_repository", "--skip-tags", "install,account", "-e", JSON.dump(ME.merge("lint_unit_command" => COMMAND + [runner])), *flags, chdir: File.join(ROOT, PROJECT))
    fail!("a dry run writes #{Dir.glob('**/*', base: work)}") if flags.include?("--check") && File.exist?(work)
    ran = Hash.new { |all, unit| all[unit] = {} }
    Dir[File.join(work, "reports/*.log")].each do |file|
      unit, check = File.basename(file, ".log").split(" ", 2)
      ending, *said = File.readlines(file, chomp: true)
      note = JSON.parse(said.last).merge("ending" => ending)
      note["at"] = note["at"].sub(%r{\A#{Regexp.escape(File.realpath(work))}/account/units/[^/]+/}, "")
      note["env"].transform_values! { |value| value.gsub(File.realpath(work), "WORK").gsub(work, "WORK") }
      note["argv"].map! { |value| value.gsub(File.realpath(work), "WORK").gsub(work, "WORK").sub(File.join(ROLES, ""), "") }
      ran[unit.gsub("__", "/").delete_prefix("lint_")][check] = note
    end
    missing = out.gsub(/\s+/, " ").scan(/\bmsg: '?"?(?:Go|Ansible) is here, and (\S+) is missing\. \S/).flatten.uniq
    [status.success?, ran, missing.sort, out]
  end
end

PINS = { "https://github.com/golangci/golangci-lint" => "v2.16.0", "https://github.com/ansible/ansible-lint" => "v26.11.1" }.freeze
hooks_file = ->(pins = PINS) { YAML.dump("repos" => [{ "repo" => "local", "hooks" => OWN.map { |id| { "id" => id } } }] + pins.map { |repo, rev| { "repo" => repo, "rev" => rev, "hooks" => [] } }) }
BARE = { "README.md" => "x\n", ".github/.pre-commit-config.yaml" => hooks_file.call }.freeze
GO = { "main.go" => "package main\n", "go.mod" => "module m\n\nrequire example.com/x v1.0.0\n", "go.sum" => "x\n", ".golangci.yml" => "x\n" }.freeze
ANSIBLE = %w[ansible.cfg galaxy.yml requirements.yml test-requirements.txt tox-ansible.ini changelogs/config.yaml scripts/check_pins.py].to_h { |file| [file, "x\n"] }.freeze
under = ->(folder, files) { files.to_h { |path, text| ["#{folder}/#{path}", text] } }
elsewhere = %w[testdata vendor third_party a/node_modules].map { |folder| under.call("#{folder}/x", GO.merge(ANSIBLE, "Dockerfile" => "FROM scratch\n")) }.reduce(:merge)

COMMON = ["hooks", "links", "spelling", "comment lines", "comment budget"].freeze
GO_CHECKS = ["structure", "gofmt", "go vet", "go mod tidy", "golangci-lint settings", "golangci-lint"].freeze
COLLECTION_CHECKS = %w[ansible-lint build].freeze
WHOLE = (COLLECTION_CHECKS + %w[pins changelog sanity]).freeze
units = ->(ran) { ran.transform_values { |checks| checks.keys.sort } }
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
  check_fails: [BARE.merge(GO, "Dockerfile" => "x\n"), { "TALKING" => "gofmt golangci-lint", "FAILING" => "lychee" }],
  dry: [MIXED, {}, "--check", "--diff"],
  dry_half: [BARE.merge("x/go.mod" => "module x\n\nrequire (\n\ty v1\n)\n"), {}, "--check"],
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
skipped = ->(ran_) { ran_["common/."]["hooks"]["env"]["SKIP"].split(",").sort }
fail!("a hook runs in one gate, and the screen has run its own: #{skipped.call(ran)}") unless skipped.call(ran) == (EARLY + %w[gitleaks no-commit-to-branch]).sort

ran = check.call(:mixed, true, everywhere.merge("go/." => GO_CHECKS + ["golangci-lint with slow"], "go/tools/x" => GO_CHECKS + ["golangci-lint with slow"], "ansible/a" => WHOLE, "ansible/b" => COLLECTION_CHECKS, "container/." => ["hadolint", "image version"]))
fail!("a language that is here runs its linter itself: #{skipped.call(ran)}") unless skipped.call(ran) == (EARLY + %w[gitleaks no-commit-to-branch ansible-lint golangci-lint-config-verify]).sort
go = ran["go/tools/x"]
fail!("Go is linted in the module's folder: #{go}") unless go.values.all? { |note| note["at"] == "checkout/tools/x" && note["env"].slice("MODULE", "GET_ACCESSORS") == { "MODULE" => "tools/x", "GET_ACCESSORS" => "false" } }
fail!("a set of build tags is a run of its own: #{go['golangci-lint with slow']}") unless go["golangci-lint with slow"]["argv"] == %w[golangci-lint run --build-tags slow ./...]
fail!("gofmt comes from the module's toolchain, and reads the module's files: #{go['gofmt']}") unless go["gofmt"]["argv"].first.match?(%r{\A/.*/bin/gofmt\z}) && go["gofmt"]["argv"].drop(1) == %w[-l main.go]
fail!("a linter is given the token") if ran.values.flat_map(&:values).any? { |note| note["secrets"] != "0" }
holders = Dir[File.join(ROOT, COLLECTION, "{roles/lint_*/{tasks,vars,templates}/*,playbooks/lint_repository.yml}")].select { |file| File.read(file).include?("lint_go_token") }.map { |file| file[%r{roles/(.*)}, 1] }
asks = load("#{COLLECTION}/roles/lint_go/tasks/install.yml").flat_map { |task| [task, *task["block"]] }.find { |task| task["environment"].to_s.include?("lint_go_token") }
fail!("the token is for one task, which is silent: #{holders}") unless holders == ["lint_go/tasks/install.yml"] && asks["no_log"] == true && !asks["ansible.builtin.command"].to_s.include?("lint_go_token")
play = load("#{COLLECTION}/playbooks/lint_repository.yml").last
fail!("what the play installs is given the token") unless play["environment"] == { "CI_GITHUB_TOKEN" => "" } && COMMAND == %w[env --unset=CI_GITHUB_TOKEN]
homes = %w[ansible/a ansible/b].map { |unit| ran[unit]["build"]["env"] }
fail!("each collection has a home and a toolchain of its own: #{homes}") unless homes.map { |env| env["HOME"] }.uniq.size == 2 && homes.all? { |env| env["HOME"].start_with?("WORK/account/units/") && env["PATH"].match?(%r{\AWORK/account/units/[^:]+/venv/bin:}) }
fail!("ansible-lint reads the whole repository, and sanity the collection") unless ran["ansible/a"]["ansible-lint"]["at"] == "checkout" && ran["ansible/a"]["sanity"].then { |note| note["at"] == "checkout/a" && note["argv"].last == "sanity-py3.12-2.19,sanity-py3.13-2.21" }
fail!("the Dockerfiles: #{ran['container/.']['hadolint']['argv']}") unless ran["container/."]["hadolint"]["argv"].drop(1).sort == %w[Dockerfile c/x.Dockerfile]
fail!("every unit has a clone of its own") unless ran.values.map { |checks| checks.values.map { |note| note["env"]["GITHUB_WORKSPACE"] }.uniq }.flatten.uniq.size == 6

ran = check.call(:switched_off, true, { "common/." => %w[hooks] })
fail!("what the caller leaves out: #{skipped.call(ran)}") unless skipped.call(ran) == (EARLY + %w[gitleaks yamllint markdownlint-cli2]).sort

check.call(:half, false, everywhere, ["c/ansible.cfg", "c/requirements.yml", "c/test-requirements.txt", "x/.golangci.yml", "x/go.sum"])
check.call(:only_settings, false, everywhere, ["galaxy.yml", "go.mod", "requirements.yml", "test-requirements.txt"])
check.call(:settings_above, false, everywhere.merge("go/a/b" => GO_CHECKS), ["ab/.golangci.yml"])
ran = check.call(:settings_of_github, true, everywhere.merge("go/a/b" => GO_CHECKS))
fail!("the settings under .github/ win: #{ran['go/a/b']['golangci-lint']}") unless ran["go/a/b"]["golangci-lint"]["argv"] == %w[golangci-lint run --config=WORK/account/units/lint_go__a__b/checkout/.github/.golangci.yml ./...]

ran = check.call(:check_fails, false, everywhere.merge("go/." => GO_CHECKS, "container/." => %w[hadolint]))
failed = ran.flat_map { |unit, checks| checks.select { |_, note| note["ending"] == "failed" }.keys.map { |name| [unit, name] } }.sort
fail!("gofmt says what is wrong and ends well, and no other linter does: #{failed}") unless failed == [["common/.", "links"], ["go/.", "gofmt"]]
out = results[:check_fails].last
fail!("what failed is named:\n#{out}") unless out.include?("1 check(s) failed: gofmt.") && out.include?("1 check(s) failed: links.")
# A dry run says what is here and what is missing, and leaves nothing behind.
check.call(:dry, true, {})
check.call(:dry_half, false, {}, ["x/.golangci.yml", "x/go.sum"])
check.call(:no_versions, false, everywhere)
fail!("both versions are asked for") unless PINS.keys.all? { |repo| results[:no_versions].last.gsub(/\s+/, " ").include?("has to pin #{repo}") }
check.call(:no_sanity, false, everywhere.merge("ansible/." => WHOLE - %w[sanity]))
check.call(:odd_folder, false, {})
fail!("a hostile name passed for a command") if results[:odd_folder].last.lines.any? { |line| line.strip.start_with?("::") }

Dir.mktmpdir("report-") do |dir|
  # What each said is shown: the failed ones last, and in the open, where GitHub reads their annotations.
  FileUtils.mkdir_p(File.join(dir, "reports"))
  File.write(File.join(dir, "reports/lint_go__tools__x gofmt.log"), "failed\n::error::gofmt needed\n")
  File.write(File.join(dir, "reports/lint_common__. links.log"), "passed\nfine\n")
  report = JOB["steps"].find { |item| item["name"] == "What each check said" }
  ok, out = bash(report["run"], { "CI_WORK" => dir, "GITHUB_STEP_SUMMARY" => File.join(dir, "summary") }, dir)
  fail!("the report: #{out}") unless ok && report["if"] == "${{ !cancelled() }}" && out == "::group::passed: common/. links\nfine\n::endgroup::\n\n==== failed: go/tools/x gofmt\n::error::gofmt needed\n"
  fail!("the summary: #{File.read(File.join(dir, 'summary'))}") unless File.read(File.join(dir, "summary")).lines.drop(2).map(&:chomp) == ["| go/tools/x gofmt | failed |", "| common/. links | passed |"]
end

# A new language is a role and a row: every role of a language has its row, and all have what each role ships.
rows = load("#{COLLECTION}/roles/lint_find/vars/main.yml")["lint_find_languages"].map { |row| row["role"] }
there = Dir[File.join(ROOT, COLLECTION, "roles/lint_*")].map { |dir| File.basename(dir) } - %w[lint_find lint_unit]
fail!("roles without a row, or rows without a role: #{rows}, #{there}") unless rows.sort == there.sort
Dir[File.join(ROLES, "lint_*")].each do |role|
  name = File.basename(role)
  %w[README.md defaults/main.yml meta/argument_specs.yml meta/main.yml tasks/main.yml].each { |file| fail!("#{name} has no #{file}") unless File.exist?(File.join(role, file)) }
  %w[default negative].product(%w[molecule.yml prepare.yml converge.yml verify.yml cleanup.yml testdata]).each do |scenario, file|
    fail!("#{name} has no scenario #{scenario} with a #{file}") unless File.exist?(File.join(ROOT, COLLECTION, "extensions/molecule/#{name}_#{scenario}", file))
  end
  spec = load("#{COLLECTION}/roles/#{name}/meta/argument_specs.yml")["argument_specs"].values.flat_map { |entry| entry["options"].keys }.uniq
  defaults = File.read(File.join(role, "defaults/main.yml")).scan(/^(?:# )?(#{name}_\w+):/).flatten
  readme = File.read(File.join(role, "README.md"))
  fail!("#{name}: an input is in its defaults, its argument specs and its README: #{spec.sort}, #{defaults.sort}") unless spec.sort == defaults.sort && spec.all? { |input| readme.include?("`#{input}`") }
  meta = load("#{COLLECTION}/roles/#{name}/meta/main.yml")
  fail!("#{name}: the licence, or the dependency on what it uses") unless meta.dig("galaxy_info", "license") == "MIT" && meta["dependencies"] == (there.include?(name) ? [{ "role" => "get_sybers.lint.lint_unit" }] : [])
end

# The collection is imported as any other: from its repository, at a tag. What is installed is all there is, and it is found by its name.
Dir.mktmpdir("import-") do |dir|
  hub = File.join(dir, "hub")
  FileUtils.mkdir_p(File.join(hub, COLLECTION))
  FileUtils.cp_r(File.join(ROOT, COLLECTION, "."), File.join(hub, COLLECTION))
  FileUtils.rm_rf([".ansible", ".tox"].map { |name| File.join(hub, COLLECTION, name) })
  git = ["git", "-C", hub, "-c", "user.name=t", "-c", "user.email=t@example.invalid", "-c", "commit.gpgsign=false", "-c", "tag.gpgsign=false"]
  [["init", "-q"], ["add", "-A"], ["commit", "-q", "-m", "x"], ["tag", "v1.0.0"]].each { |step| system(*git, *step, exception: true) }
  File.write(File.join(dir, "requirements.yml"), YAML.dump("collections" => [{ "name" => "git+file://#{hub}#/#{COLLECTION}/", "type" => "git", "version" => "v1.0.0" }]))
  File.write(File.join(dir, "site.yml"), "---\n- name: Lint\n  ansible.builtin.import_playbook: get_sybers.lint.lint_repository\n")
  File.write(File.join(dir, "ansible.cfg"), "")
  env = { "LANG" => "C.UTF-8", "ANSIBLE_HOME" => File.join(dir, "home"), "ANSIBLE_COLLECTIONS_PATH" => File.join(dir, "installed"), "ANSIBLE_CONFIG" => File.join(dir, "ansible.cfg") }
  out, status = Open3.capture2e(env, "ansible-galaxy", "collection", "install", "--offline", "-r", "requirements.yml", "-p", "installed", chdir: dir)
  fail!("the collection is not installed: #{out}") unless status.success?
  there = Dir.children(File.join(dir, "installed", COLLECTION)).sort
  fail!("what is installed: #{there}") unless there == %w[CHANGELOG.md FILES.json LICENSE MANIFEST.json Makefile README.md changelogs extensions meta playbooks requirements.txt requirements.yml roles].sort
  out, status = Open3.capture2e(env, "ansible-playbook", "-i", "localhost,", "--list-tasks", "site.yml", chdir: dir)
  fail!("a playbook does not import the play by its name: #{out}") unless status.success? && out.include?("Find what is here to lint")
end
MUST_HAVE = load("templates/ci-ansible.yml").dig("jobs", "lint", "with", "must-have").split
lacks = MUST_HAVE.reject { |file| File.exist?(File.join(ROOT, COLLECTION, file)) }
fail!("BalrogsGate asks every collection for these, and its own lacks them: #{lacks}") unless lacks.empty?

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
