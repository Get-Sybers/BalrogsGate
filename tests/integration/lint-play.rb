# The plays of the gate Lint, run whole on small repositories: each language is found by its own files and linted with its role,
# with a stand-in that notes each check in place of running it. The scenarios of the roles run the linters themselves.
require "etc"
require "fileutils"
require "json"
require "open3"
require "tmpdir"
require "yaml"

ROOT = File.expand_path("../..", __dir__)
COLLECTION = "ansible_collections/get_sybers/pre_commit"
ROLES = File.join(ROOT, COLLECTION, "roles")
def load(path) = YAML.safe_load_file(File.join(ROOT, path))
def inputs(workflow) = (workflow["on"] || workflow[true]).dig("workflow_call", "inputs")
def fail!(message) = raise(message)
def bash(script, env, dir)
  out, status = Open3.capture2e(env, "bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", script, chdir: dir)
  [status.success?, out]
end
LINT = load(".github/workflows/reusable-gate-lint.yml")
JOB = LINT["jobs"].fetch("lint")
# The hooks that the gate Screen has run before, and all that BalrogsGate has.
EARLY = load(".github/workflows/reusable-gate-screen.yml")["jobs"].values.first["steps"].find { |step| step["id"] == "hooks" }.dig("env", "EARLY").split.freeze
OWN = load(".github/.pre-commit-config.yaml")["repos"].flat_map { |repo| repo["hooks"].map { |hook| hook["id"] } }.freeze

# Runs the play, with a stand-in in place of every linter and without what installs them: the scenarios of the roles do that.
# They also run as the accounts of the machine; here nothing changes its account, and no account is made.
# Returns [passed, { unit => { check => how it ended, its arguments, folder and environment } }, the files that are missing, output].
KEPT = %w[SKIP PATH HOME GITHUB_WORKSPACE TOX_OVERRIDE].freeze
NOTE = <<~'SH'.sub("KEPT", KEPT.join(" ")).freeze
  #!/usr/bin/env bash
  # Notes what it was run with on its second output: the first one is what a linter says.
  set -euo pipefail
  here="$(for name in KEPT; do if [[ -v "$name" ]]; then jq -n --arg name "$name" --arg value "${!name}" '{($name): $value}'; fi; done | jq -cs add)"
  secrets="$(env | grep -c 'a-secret' || true)"
  jq -cn --arg at "$PWD" --argjson env "$here" --arg secrets "$secrets" '{argv: $ARGS.positional, at: $at, secrets: $secrets, env: $env}' --args -- "$@" >&2
  if [[ " $* " == *" --gh-matrix "* ]]; then echo "envlist=${ENVIRONMENTS:-[{\"name\": \"sanity-py3.13-2.21\"\}, {\"name\": \"sanity-py3.12-2.19\"\}]}" > "$GITHUB_OUTPUT"; fi
  if [[ " $* " == *" --output "*"/scc.json "* ]]; then echo '[]' > "$RUNNER_TEMP/scc.json"; fi
  if [[ " ${TALKING:-} " == *" ${1##*/} "* ]]; then echo "it says something"; fi
  [[ " ${FAILING:-} " != *" ${1##*/} "* ]]
SH
ME = { "ansible_become" => false, "pre_commit_unit_account" => Etc.getpwuid.name, "pre_commit_unit_account_group" => Etc.getgrgid(Process.gid).name }.freeze
# What a role finds out by itself is run by nothing that could note it.
NATIVE = ["checksums", "comment blocks", "comment budget", "digests", "documents", "structure", "image version", "plan wording", "tracking markers"].freeze
def repository(source, files)
  FileUtils.mkdir_p(source)
  files.each do |path, text|
    FileUtils.mkdir_p(File.join(source, File.dirname(path)))
    # No two files are equal, or the structure of a module would object.
    File.write(File.join(source, path), text == "x\n" ? "# #{path}\n" : text)
  end
  git = ["git", "-C", source, "-c", "user.name=t", "-c", "user.email=t@example.invalid", "-c", "commit.gpgsign=false"]
  system("git", "init", "-q", source, exception: true)
  system(*git, "add", "-A", exception: true)
  system(*git, "commit", "-q", "-m", "x", exception: true)
end
def lint(files, env = {}, *flags)
  Dir.mktmpdir("lint-") do |dir|
    source, work, runner = %w[source work note.sh].map { |name| File.join(dir, name) }
    repository(source, files)
    File.write(runner, NOTE, perm: 0o755)
    defaults = inputs(LINT).to_h { |name, input| ["LINT_#{name.upcase.tr('-', '_')}", input["default"].to_s] }
    out, status = Open3.capture2e({ "LANG" => "C.UTF-8", "ANSIBLE_HOME" => File.join(dir, "home"), "GOTOOLCHAIN" => "local" }.merge(defaults, { "CI_SOURCE" => source, "CI_WORK" => work, "CI_GITHUB_TOKEN" => "a-secret", "GH_TOKEN" => nil, "GITHUB_EVENT_NAME" => "push", "GITHUB_REPOSITORY" => "Owner/Repo", "LINT_ANSIBLE_PYTHON" => "3" }, env),
                                  "ansible-playbook", "get_sybers.pre_commit.lint_repository", "--skip-tags", "install,account", "-e", JSON.dump(ME.merge("pre_commit_unit_command" => [runner])), *flags, chdir: ROOT)
    fail!("a dry run writes #{Dir.glob('**/*', base: work)}") if flags.include?("--check") && File.exist?(work)
    ran = Hash.new { |all, unit| all[unit] = {} }
    Dir[File.join(work, "reports/*.log")].each do |file|
      unit, check = File.basename(file, ".log").split(" ", 2)
      ending, *said = File.readlines(file, chomp: true)
      next ran[unit.gsub("__", "/").delete_prefix("pre_commit_")][check] = { "ending" => ending, "said" => said, "secrets" => "0", "at" => "", "env" => {}, "argv" => [] } if NATIVE.include?(check) || (check == "changelog" && unit.start_with?("pre_commit_common"))
      note = JSON.parse(said.last).merge("ending" => ending)
      note["at"] = note["at"].sub(%r{\A#{Regexp.escape(File.realpath(work))}/account/units/[^/]+/}, "")
      note["env"].transform_values! { |value| value.gsub(File.realpath(work), "WORK").gsub(work, "WORK") }
      note["argv"].map! { |value| value.gsub(File.realpath(work), "WORK").gsub(work, "WORK").sub(File.join(ROLES, ""), "") }
      ran[unit.gsub("__", "/").delete_prefix("pre_commit_")][check] = note
    end
    missing = out.gsub(/\s+/, " ").scan(/\bmsg: '?"?(?:Go|Ansible) is here, and (\S+) is missing\. \S/).flatten.uniq
    [status.success?, ran, missing.sort, out]
  end
end

PINS = { "https://github.com/golangci/golangci-lint" => "v2.16.0", "https://github.com/ansible/ansible-lint" => "v26.11.1" }.freeze
hooks_file = ->(pins = PINS) { YAML.dump("repos" => [{ "repo" => "local", "hooks" => OWN.map { |id| { "id" => id } } }] + pins.map { |repo, rev| { "repo" => repo, "rev" => rev, "hooks" => [] } }) }
BARE = { "README.md" => "x\n", ".github/.pre-commit-config.yaml" => hooks_file.call }.freeze
GO = { "main.go" => "package main\n", "go.mod" => "module github.com/Owner/Repo\n\nrequire example.com/x v1.0.0\n", "go.sum" => "x\n", ".golangci.yml" => "x\n" }.freeze
pins = ->(*names) { names.map { |name| "#{name}==1.0 --hash=sha256:#{'0' * 64}\n" }.join }
ANSIBLE = %w[ansible.cfg requirements.yml tox-ansible.ini changelogs/config.yaml scripts/check_pins.py].to_h { |file| [file, "x\n"] }
  .merge("galaxy.yml" => "namespace: example\nname: x\n", "test-requirements.txt" => pins.call("ansible-core", "ansible-lint", "antsibull-changelog", "tox", "tox-ansible")).freeze
under = ->(folder, files) { files.to_h { |path, text| ["#{folder}/#{path}", text] } }
elsewhere = %w[testdata vendor third_party a/node_modules].map { |folder| under.call("#{folder}/x", GO.merge(ANSIBLE, "Dockerfile" => "FROM scratch\n").transform_values { |text| text == "x\n" ? text : "#{text}// #{folder}\n" }) }.reduce(:merge)

COMMON = ["hooks", "links", "spelling", "checksums", "documents", "changelog", "plan wording", "comment blocks", "tracking markers", "comment lines", "comment budget"].freeze
GO_CHECKS = ["structure", "gofmt", "go vet", "go mod tidy", "golangci-lint settings", "golangci-lint"].freeze
COLLECTION_CHECKS = %w[ansible-lint].freeze
WHOLE = (COLLECTION_CHECKS + %w[pins changelog sanity]).freeze
units = ->(ran) { ran.transform_values { |checks| checks.keys.sort } }
MIXED = BARE.merge(elsewhere, GO, under.call("tools/x", GO.except(".golangci.yml", "go.sum").merge("go.mod" => "module github.com/Owner/Repo/tools/x\n", "main.go" => "package main // x\n")), under.call("a", ANSIBLE.except("ansible.cfg")),
                   under.call("b", { "galaxy.yml" => "x\n", "requirements.yml" => "x\n", "requirements.txt" => pins.call("ansible-core", "ansible-lint") }), "ansible.cfg" => "x\n",
                   "Dockerfile" => "ARG V=v1.0.0\nFROM scratch\n", "c/x.Dockerfile" => "x\n", "c/Dockerfile.j2" => "x\n", "Dockerfile.dockerignore" => "x\n").freeze

# Each case is a run of the play, and they are run side by side.
CASES = {
  nothing: [BARE.merge(elsewhere)],
  mixed: [MIXED, { "LINT_GO_TAGS" => "slow", "LINT_VERSION_ARG" => "V" }],
  switched_off: [BARE, { "LINT_LINKS" => "false", "LINT_SPELLING" => "false", "LINT_CURRENT" => "false", "LINT_CHANGELOG" => "false", "LINT_PLAN_WORDING" => "false", "LINT_TRACKING_MARKERS" => "false", "LINT_COMMENT_BLOCK" => "0", "LINT_COMMENT_BUDGET" => "0", "LINT_MARKDOWN" => "false", "LINT_SKIP_HOOKS" => "yamllint,mine" }],
  half: [BARE.merge("x/go.mod" => "module x\n\nrequire (\n\ty v1\n)\n", "c/galaxy.yml" => "x\n")],
  only_settings: [BARE.merge("ansible.cfg" => "x\n", "go.sum" => "x\n", ".golangci.yml" => "x\n")],
  settings_above: [BARE.merge("a/.golangci.toml" => "x\n", "a/b/go.mod" => "module github.com/Owner/Repo/a/b\n", "ab/go.mod" => "module github.com/Owner/Repo/ab\n")],
  settings_of_github: [BARE.merge(".github/.golangci.yml" => "x\n", "a/b/go.mod" => "module github.com/Owner/Repo/a/b\n")],
  check_fails: [BARE.merge(GO, "Dockerfile" => "x\n"), { "TALKING" => "gofmt golangci-lint", "FAILING" => "lychee" }],
  dry: [MIXED, {}, "--check", "--diff"],
  dry_half: [BARE.merge("x/go.mod" => "module x\n\nrequire (\n\ty v1\n)\n"), {}, "--check"],
  no_versions: [{ "README.md" => "x\n", ".pre-commit-config.yaml" => hooks_file.call({}) }.merge(GO, ANSIBLE)],
  no_sanity: [BARE.merge(ANSIBLE), { "ENVIRONMENTS" => "[]" }],
  old_core: [BARE.merge(ANSIBLE), { "ENVIRONMENTS" => '[{"name": "sanity-py3.13-2.18"}]' }],
  no_checksum: [BARE.merge(ANSIBLE, "test-requirements.txt" => "ansible-core==1.0\nansible-lint==1.0\nantsibull-changelog==1.0\ntox==1.0\ntox-ansible==1.0\n")],
  no_linter: [BARE.merge(ANSIBLE, "test-requirements.txt" => pins.call("ansible-core", "tox", "tox-ansible"))],
  odd_folder: [BARE.merge("a\n::add-mask::x/go.mod" => "module m\n")],
  one_alone: [MIXED, { "LINT_ONLY" => "pre_commit_go/tools/x" }],
  common_alone: [MIXED, { "LINT_ONLY" => "pre_commit_common/." }],
  none_such: [MIXED, { "LINT_ONLY" => "pre_commit_go/tools/y" }],
  no_unit: [MIXED, { "LINT_ONLY" => "../x" }]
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

ran = check.call(:mixed, true, everywhere.merge("go/." => GO_CHECKS + ["golangci-lint with slow"], "go/tools/x" => GO_CHECKS + ["golangci-lint with slow"], "ansible/a" => WHOLE, "ansible/b" => COLLECTION_CHECKS, "container/." => ["hadolint", "digests", "image version"]))
fail!("a language that is here runs its linter itself: #{skipped.call(ran)}") unless skipped.call(ran) == (EARLY + %w[gitleaks no-commit-to-branch ansible-lint golangci-lint-config-verify]).sort
go = ran["go/tools/x"]
fail!("Go is linted in the module's folder: #{go}") unless go.except("structure").values.all? { |note| note["at"] == "checkout/tools/x" }
fail!("a set of build tags is a run of its own: #{go['golangci-lint with slow']}") unless go["golangci-lint with slow"]["argv"] == %w[golangci-lint run --build-tags slow ./...]
fail!("gofmt comes from the module's toolchain, and reads the module's files: #{go['gofmt']}") unless go["gofmt"]["argv"].first.match?(%r{\A/.*/bin/gofmt\z}) && go["gofmt"]["argv"].drop(1) == %w[-l main.go]
fail!("a linter is given the token") if ran.values.flat_map(&:values).any? { |note| note["secrets"] != "0" }
holders = Dir[File.join(ROOT, COLLECTION, "{roles/pre_commit_*/{tasks,vars,templates}/*,playbooks/lint_repository.yml}")].select { |file| File.read(file).include?("pre_commit_go_token") }.map { |file| file[%r{roles/(.*)}, 1] }
asks = load("#{COLLECTION}/roles/pre_commit_go/tasks/install.yml").flat_map { |task| [task, *task["block"]] }.find { |task| task["environment"].to_s.include?("pre_commit_go_token") }
fail!("the token is for one task, which is silent: #{holders}") unless holders == ["pre_commit_go/tasks/install.yml"] && asks["no_log"] == true && !asks["ansible.builtin.command"].to_s.include?("pre_commit_go_token")
play = load("#{COLLECTION}/playbooks/lint_repository.yml").last
fail!("what the play installs is given the token") unless play["environment"] == { "CI_GITHUB_TOKEN" => "" }
homes = %w[ansible/a ansible/b].map { |unit| ran[unit]["ansible-lint"]["env"] }
fail!("each collection has a home and a toolchain of its own: #{homes}") unless homes.map { |env| env["HOME"] }.uniq.size == 2 && homes.all? { |env| env["HOME"].start_with?("WORK/account/units/") && env["PATH"].match?(%r{\AWORK/account/units/[^:]+/venv/bin:}) }
read = %w[ansible/a ansible/b].to_h { |unit| [unit, ran[unit]["ansible-lint"].values_at("at", "argv")] }
fail!("ansible-lint reads every file once: the first collection with all that is in none, and each other one by its folder: #{read}") unless read ==
  { "ansible/a" => ["checkout", %w[ansible-lint --profile production --exclude b]], "ansible/b" => ["checkout", %w[ansible-lint --profile production b]] }
fail!("sanity is run in the collection") unless ran["ansible/a"]["sanity"].then { |note| note["at"] == "checkout/a" && note["argv"].last == "sanity-py3.12-2.19,sanity-py3.13-2.21" }
told = ran["ansible/a"]["sanity"]["env"]["TOX_OVERRIDE"].split(";")
fail!("tox takes its packages from elsewhere: #{told}") unless told.size == 4 && told.grep(%r{\Atestenv:sanity-py3\.\d+-2\.\d+\.deps=-r WORK/environments/pre_commit_ansible__a/lists/sanity-py3\.\d+-2\.\d+\.txt\z}).size == 2
fail!("the Dockerfiles: #{ran['container/.']['hadolint']['argv']}") unless ran["container/."]["hadolint"]["argv"].drop(1).sort == %w[Dockerfile c/x.Dockerfile]
fail!("every unit has a clone of its own") unless ran.values.map { |checks| checks.values.filter_map { |note| note["env"]["GITHUB_WORKSPACE"] }.uniq }.flatten.uniq.size == 6

# Nothing switches the checksums off.
ran = check.call(:switched_off, true, { "common/." => %w[hooks checksums] })
fail!("what the caller leaves out: #{skipped.call(ran)}") unless skipped.call(ran) == (EARLY + %w[gitleaks yamllint markdownlint-cli2]).sort

check.call(:half, false, everywhere, ["c/ansible.cfg", "c/requirements.yml", "c/test-requirements.txt", "x/.golangci.yml", "x/go.sum"])
check.call(:only_settings, false, everywhere, ["galaxy.yml", "go.mod", "requirements.yml", "test-requirements.txt"])
check.call(:settings_above, false, everywhere.merge("go/a/b" => GO_CHECKS), ["ab/.golangci.yml"])
ran = check.call(:settings_of_github, true, everywhere.merge("go/a/b" => GO_CHECKS))
fail!("the settings under .github/ win: #{ran['go/a/b']['golangci-lint']}") unless ran["go/a/b"]["golangci-lint"]["argv"] == %w[golangci-lint run --config=WORK/account/units/pre_commit_go__a__b/checkout/.github/.golangci.yml ./...]

ran = check.call(:check_fails, false, everywhere.merge("go/." => GO_CHECKS, "container/." => %w[hadolint digests]))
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
{ old_core: [WHOLE - %w[sanity], "tox-ansible.ini asks for ansible-core 2.18. BalrogsGate has the packages of 2.19, 2.20, 2.21."], no_checksum: [[], "every package that comes along, each with its checksums."],
  no_linter: [[], "It lacks ansible-lint, antsibull-changelog."] }.each do |name, (checks, message)|
  check.call(name, false, everywhere.merge(checks.empty? ? {} : { "ansible/." => checks }))
  fail!("#{name}: it has to say why: #{results[name].last}") unless results[name].last.gsub(/\s+/, " ").include?(message)
end
check.call(:odd_folder, false, {})
fail!("a hostile name passed for a command") if results[:odd_folder].last.lines.any? { |line| line.strip.start_with?("::") }

# One part alone is what a job of the gate lints. The others are there all the same: their linters are no hooks of the common part.
check.call(:one_alone, true, { "go/tools/x" => GO_CHECKS })
ran = check.call(:common_alone, true, everywhere)
fail!("a hook of a language that another job lints: #{skipped.call(ran)}") unless skipped.call(ran) == (EARLY + %w[gitleaks no-commit-to-branch ansible-lint golangci-lint-config-verify]).sort
{ none_such: "pre_commit_find_only is pre_commit_go/tools/y, and there is no such folder of a language.", no_unit: "pre_commit_find_only a role with a folder, or nothing." }.each do |name, message|
  check.call(name, false, {})
  fail!("#{name}: it has to say why: #{results[name].last}") unless results[name].last.gsub(/\s+/, " ").include?(message)
end

# What the jobs are for is what the other play finds, by the same role.
def find(files)
  Dir.mktmpdir("find-") do |dir|
    repository(File.join(dir, "source"), files)
    env = { "LANG" => "C.UTF-8", "ANSIBLE_HOME" => File.join(dir, "home"), "CI_SOURCE" => File.join(dir, "source"), "CI_WORK" => File.join(dir, "work"), "GITHUB_OUTPUT" => File.join(dir, "output"), "GITHUB_REPOSITORY" => "Owner/Repo" }
    out, status = Open3.capture2e(env, "ansible-playbook", "get_sybers.pre_commit.find_languages", chdir: ROOT)
    fail!("the play that finds: #{out}") unless status.success? && File.read(File.join(dir, "output")).match?(/\Ajobs=\[.*\]\n\z/)
    JSON.parse(File.read(File.join(dir, "output")).delete_prefix("jobs="))
  end
end
found = find(MIXED.merge("other/x/go.mod" => "module github.com/Owner/Repo/other/x\n"))
fail!("the jobs: #{found}") unless found.map { |job| job.values_at("technology", "task", "unit") } ==
  [["Repository", "hooks and documents", "pre_commit_common/."], ["Go", "Repo", "pre_commit_go/."], ["Go", "other/x", "pre_commit_go/other/x"], ["Go", "tools/x", "pre_commit_go/tools/x"],
   ["Ansible", "a", "pre_commit_ansible/a"], ["Ansible", "b", "pre_commit_ansible/b"], ["Container", "Dockerfiles", "pre_commit_container/."]]

Dir.mktmpdir("report-") do |dir|
  # What each said is shown: the failed ones last, and in the open, where GitHub reads their annotations.
  FileUtils.mkdir_p(File.join(dir, "reports"))
  File.write(File.join(dir, "reports/pre_commit_go__tools__x gofmt.log"), "failed\n::error::gofmt needed\n")
  File.write(File.join(dir, "reports/pre_commit_common__. links.log"), "passed\nfine\n")
  report = JOB["steps"].find { |item| item["name"] == "What each check said" }
  ok, out = bash(report["run"], { "CI_WORK" => dir, "GITHUB_STEP_SUMMARY" => File.join(dir, "summary") }, dir)
  fail!("the report: #{out}") unless ok && report["if"] == "${{ !cancelled() }}" && out == "::group::passed: common/. links\nfine\n::endgroup::\n\n==== failed: go/tools/x gofmt\n::error::gofmt needed\n"
  fail!("the summary: #{File.read(File.join(dir, 'summary'))}") unless File.read(File.join(dir, "summary")).lines.drop(2).map(&:chomp) == ["| go/tools/x gofmt | failed |", "| common/. links | passed |"]
end

puts "lint play: ok"
