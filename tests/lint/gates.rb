# The gates Screen and Lint. No check of the tiers is lost between the two, each language has a role with every flag of the
# workflows, and every task of the roles has the right account. tests/integration/lint-play.rb runs the plays.
require "fileutils"
require "json"
require "open3"
require "tmpdir"
require "yaml"
require_relative "../support/expression"

ROOT = File.expand_path("../..", __dir__)
COLLECTION = "ansible_collections/get_sybers/pre_commit"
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
STEPS = SCREEN_JOB["steps"]
def step(name) = STEPS.find { |item| item["name"] == name } || fail!("the screen has no step #{name}")
ROLES = File.join(ROOT, COLLECTION, "roles")
fail!("a role holds a script") unless Dir[File.join(ROLES, "*/files/*")].all? { |file| file.end_with?(".txt") }
# The checks of the tables, each as the text of its row: a flag is held against it by name.
ROWS = %w[common go ansible container].to_h do |language|
  text = File.read(File.join(ROLES, "pre_commit_#{language}/vars/main.yml"), encoding: "UTF-8")
  text += File.read(File.join(ROLES, "pre_commit_go/templates/tag-checks.yml.j2"), encoding: "UTF-8") if language == "go"
  [language, text.scan(/^ *(?:- )?name: (.+)\n((?:(?! *(?:- )?name: ).*\n)+)/).to_h { |name, row| [name, row] }]
end
# The names of the sanity environments are no check: a task of its own asks for them.
ROWS["ansible"]["sanity environments"] = File.read(File.join(ROLES, "pre_commit_ansible/tasks/sanity.yml"), encoding: "UTF-8")
HOOKS = "Every hook over every file"
SETUP = ["Cache hook environments", "Install prek", HOOKS].freeze
# The play does these itself: it runs markdownlint-cli2 with the other hooks, reads each version from the hooks' file, has a
# cache of its own, and installs with modules what tool-pins.yml and the hooks' file pin. The last three belong to the tests.
OTHERWISE = ["Require the markdownlint-cli2 hook in .pre-commit-config.yaml", "Markdown style", "Find the golangci-lint pin in .pre-commit-config.yaml",
             "Set up Go", "Set up Python", "Take up the modules and builds of an earlier run", "Cache pinned collections",
             "Checkout the play of this very workflow", "Take every package from a list with checksums", "Let pip find those packages and nothing else",
             "Install lychee (checksum pinned)", "Install typos (checksum pinned)", "Install scc (checksum pinned)", "Install hadolint (checksum pinned)",
             "Install golangci-lint from its release", "Install toolchain", "Install pinned collections", "Give them to the environment",
             "Keep Ansible Galaxy out of reach", "The inputs agree", "Name each environment and its Python for the matrix"].freeze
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
  "Generate supported sanity environments" => ["ansible", ["sanity environments"]],
  "Run tox-ansible sanity environment" => ["ansible", ["sanity"]],
  "Lint the Dockerfile of every image" => ["container", ["hadolint"]]
}.freeze
# A step that the role makes itself, with tasks: the file of them, and the name of the check. tests/integration/native-checks.rb holds both to
# the same faults.
AS_TASKS = {
  "Hold every file and the repository to the budget" => ["common", "comments", "comment budget"],
  "The documents keep up with the files" => %w[common documents documents],
  "Structure of the module" => %w[go structure structure],
  "Hold every Dockerfile to its version" => ["container", "version", "image version"]
}.freeze
linting = %w[lint docs latest-release openssf].flat_map { |name| workflow(name)["jobs"].values.flat_map { |job| Array(job["steps"]) } }
linting += [%w[go lint], %w[ansible collection], %w[ansible sanity], %w[container hadolint], %w[image-version version]].flat_map { |name, job| workflow(name).dig("jobs", job, "steps") }
missed = AS_ROWS.keys + AS_TASKS.keys - linting.map { |item| item["name"] }
fail!("no workflow has these steps any more: #{missed}") unless missed.empty?
linting.reject { |item| checkout?(item) || OTHERWISE.include?(item["name"]) }.uniq { |item| [item["name"], item["run"]] }.each do |item|
  screened = STEPS.any? { |mine| mine["name"] == item["name"] && mine["run"] == item["run"] && mine["uses"] == item["uses"] }
  language, names = AS_ROWS[item["name"]]
  if names
    rows = names.map { |name| ROWS.fetch(language)[name] || fail!("pre_commit_#{language} has no check #{name}") }.join
    # The settings of golangci-lint are put together at run time, and the case settings_of_github reads them.
    told = item["run"].sub("set -euo pipefail\n", "").scan(/(?<=[\s(])--?[a-z][\w-]+(?=[\s)]|$)/).uniq - (language == "go" ? %w[--config] : [])
    lost = told.reject { |flag| rows.include?("'#{flag}'") }
    fail!("#{item['name']} is told #{lost}, and pre_commit_#{language} does not") unless lost.empty?
  elsif screened || SETUP.include?(item["name"])
    fail!("#{item['name']} is in the screen and in a role") if AS_TASKS.key?(item["name"])
  else
    role, file, name = AS_TASKS[item["name"]] || fail!("#{item['name']} is in no gate")
    template = File.read(File.join(ROLES, "pre_commit_#{role}/templates/#{file}.yml.j2"), encoding: "UTF-8")
    fail!("pre_commit_#{role} does not make the check #{name}") unless template.include?("\nname: #{name}\n") && File.file?(File.join(ROLES, "pre_commit_#{role}/tasks/#{file}.yml"))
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

# ---- the two plays of the gate Lint: one finds, and the other lints what a job is for
LINT = workflow("gate-lint")
FIND, JOB = LINT["jobs"].values_at("find", "lint")
PROJECT = "."
{ FIND => ["find", "find_languages"], JOB => ["lint", "lint_repository"] }.each do |job, (id, name)|
  controller = job["steps"].find { |item| item.dig("with", "path") == "controller" }["with"]
  fail!("the plays are those of this very workflow, whoever calls it") unless controller["repository"] == "${{ job.workflow_repository }}" && controller["ref"] == "${{ job.workflow_sha }}" && controller["persist-credentials"] == false
  play = job["steps"].find { |item| item["id"] == id }
  fail!("#{name} has a project of its own, and finds no ansible.cfg of the change") unless play["working-directory"] == "controller" && play["run"].end_with?("\n\"$CI_WORK/ansible/bin/ansible-playbook\" get_sybers.pre_commit.#{name}\n")
  Dir.mktmpdir("stop-") do |dir|
    FileUtils.mkdir_p(File.join(dir, "ansible/bin"))
    File.write(File.join(dir, "ansible/bin/ansible-playbook"), "#!/bin/sh\necho ::add-mask::x\nexit 3\n", perm: 0o755)
    ok, out = bash(play["run"], { "CI_WORK" => dir }, dir)
    token = out[/\A::stop-commands::([0-9a-f-]{36})$/, 1]
    fail!("what the play says is no command, and its failure counts: #{out}") unless !ok && token && out.lines.map(&:chomp) == ["::stop-commands::#{token}", "::add-mask::x", "::#{token}::"]
  end
end
PLAY = JOB["steps"].find { |item| item["id"] == "lint" }
# Every input reaches the play, and every variable that a role reads is given to it.
given = PLAY["env"].select { |key, _| key.start_with?("LINT_", "CI_") }
fail!("a job lints what it is for, and nothing else") unless given["LINT_ONLY"] == "${{ matrix.unit }}"
inputs(LINT).each_key { |name| fail!("the input #{name} reaches nothing") unless given["LINT_#{name.upcase.tr('-', '_')}"] == "${{ inputs.#{name} }}" }
read = Dir[File.join(ROOT, PROJECT, "inventory/group_vars/all/*.yml")].flat_map { |file| File.read(file).scan(/env', '((?:LINT|CI)_\w+)'/).flatten }.uniq
fail!("read and not given, or given and not read: #{read.sort}, #{(given.keys + JOB['env'].keys).sort}") unless read.sort == (given.keys + JOB["env"].keys).sort
# An input means here what it means in the tier or the gate it is from. The default of skip-hooks is another: Markdown is one of the hooks.
%w[lint docs].each do |tier|
  (inputs(workflow(tier)).keys & inputs(LINT).keys - ["skip-hooks"]).each { |name| fail!("the input #{name} is another than that of its tier") unless inputs(LINT)[name] == inputs(workflow(tier))[name] }
end
{ "go-vet-flags" => %w[go vet-flags], "go-tags" => %w[go tags], "go-get-accessors" => %w[go get-accessors], "ansible-python" => %w[ansible python] }.each do |mine, (gate, name)|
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
tasks = Dir[File.join(ROLES, "pre_commit_*/tasks/*.yml")].flat_map { |file| flat(YAML.safe_load_file(file)) }
root, others = tasks.partition { |task| task["become"] && !task.key?("become_user") }
fail!("as root: #{root.map { |task| task['name'] }}") unless root.map { |task| task["name"] } == ["Make the group", "Make the account, which nobody can log in to", "Look whose the folder of the account is", "Hand it over", "Make the folder of the account"].map { |name| "account | #{name}" }
lints, runner = others.partition { |task| task["become"] }
lints.each { |task| fail!("#{task['name']}: the account, or its surroundings") unless task["become_user"] == "{{ pre_commit_unit_account }}" && task["environment"].to_s.match?(/\A{{ pre_commit_(unit|ansible)_surroundings( \||\s*}})/) }
into = lints.find { |task| task["name"] == "environments | Install the pinned collections into each" }
fail!("a collection beside this one counts as installed in an environment that has none") unless into["environment"].include?("{'ANSIBLE_COLLECTIONS_PATH': item['path']}")
fail!("a task starts a shell") if tasks.any? { |task| task["ansible.builtin.shell"] || task["ansible.builtin.script"] || task.dig("ansible.builtin.command", "argv").to_s.match?(/\b(?:ba|z|da)?sh\b/) }
runs = runner.select { |task| task.keys.intersect?(%w[command shell script raw pip git].map { |name| "ansible.builtin.#{name}" }) }.map { |task| task["name"] }
# The two of pre_commit_tools are no part of the gate. They ask a program for its version, on a machine that is no runner.
ASKED = ["install | Ask the download for its version of {{ __pre_commit_tools_name }}", "tool | Ask this machine for its {{ __pre_commit_tools_name }}"].freeze
fail!("as the user of the run: #{runs}") unless (runs - ASKED).sort == ["install | Ask who built the release", "install | Install prek, held to its checksums", "list | Read the commit from git",
                                                                         "list | Read the tracked files from git", "packages | Fetch each once, held to its checksum", "place | Copy the repository of the checkout"] && (ASKED - runs).empty?
settings = File.read(File.join(ROOT, PROJECT, "ansible.cfg"))
fail!("what is installed goes into the first path, and there it would be linted as ours") unless settings.match?(%r{^collections_path = \.ansible/collections:\.:})
fail!("nothing changes its account by default") unless settings.match?(/^become = false$/) && settings.match?(/^become_ask_pass = false$/) && settings.match?(/^pipelining = true$/)
fail!("the account cannot enter the home of the runner") unless JOB["env"]["CI_WORK"] == "/var/tmp/balrogsgate-lint"
cached = JOB["steps"].find { |item| item["uses"].to_s.start_with?("actions/cache@") }.dig("with", "path").split
fail!("the cache is the account's: #{cached}") unless cached.any? && cached.all? { |path| path.start_with?("#{JOB['env']['CI_WORK']}/account/cache/") }
key = JOB["steps"].find { |item| item["uses"].to_s.start_with?("actions/cache@") }["with"]
fail!("jobs that run side by side each have a cache of their own") unless key.values_at("key", "restore-keys").all? { |text| text.start_with?("gate-lint-${{ runner.os }}-${{ matrix.unit }}-") }


# A new language is a role and a row: every role of a language has its row. tests/lint/ansible-standards.rb holds what each role ships.
rows = load("#{COLLECTION}/roles/pre_commit_find/vars/main.yml")["pre_commit_find_languages"].map { |row| row["role"] }
there = Dir[File.join(ROOT, COLLECTION, "roles/pre_commit_*")].map { |dir| File.basename(dir) } - %w[pre_commit_environments pre_commit_find pre_commit_tools pre_commit_unit]
fail!("roles without a row, or rows without a role: #{rows}, #{there}") unless rows.sort == there.sort
Dir[File.join(ROLES, "pre_commit_*")].each do |role|
  name = File.basename(role)
  spec = load("#{COLLECTION}/roles/#{name}/meta/argument_specs.yml")["argument_specs"].values.flat_map { |entry| entry["options"].keys }.uniq
  defaults = File.read(File.join(role, "defaults/main.yml")).scan(/^(?:# )?(#{name}_\w+):/).flatten
  readme = File.read(File.join(role, "README.md"))
  fail!("#{name}: an input is in its defaults, its argument specs and its README: #{spec.sort}, #{defaults.sort}") unless spec.sort == defaults.sort && spec.all? { |input| readme.include?("`#{input}`") }
  meta = load("#{COLLECTION}/roles/#{name}/meta/main.yml")
  fail!("#{name}: the licence, or the dependency on what it uses") unless meta.dig("galaxy_info", "license") == "MIT" && meta["dependencies"] == (there.include?(name) ? [{ "role" => "get_sybers.pre_commit.pre_commit_unit" }] : [])
end

puts "gates: ok"
