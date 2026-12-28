require "fileutils"
require "json"
require "open3"
require "securerandom"
require "tmpdir"
require "yaml"

ROOT = File.expand_path("../..", __dir__)
SHA = /\A(?:[0-9a-f]{40}|[0-9a-f]{64})\z/
GITHUB = %r{\Agit\+https://github\.com/[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+\.git(#/[A-Za-z0-9_./-]*)?\z}
HUB_COLLECTION = "git+https://github.com/Get-Sybers/BalrogsGate.git#/ansible_collections/get_sybers/"

def git(dir, *args)
  out, err, status = Open3.capture3("git", *args, chdir: dir)
  raise "git #{args.join(' ')}: #{err}" unless status.success?
  out.strip
end

# A file whose text is nil is removed.
def commit(dir, files)
  files.each do |path, text|
    dest = File.join(dir, path)
    FileUtils.mkdir_p(File.dirname(dest))
    text.nil? ? FileUtils.rm(dest) : File.write(dest, text)
  end
  git(dir, "add", "-A")
  git(dir, "commit", "-qm", "test change")
  git(dir, "rev-parse", "HEAD")
end

def merge_candidate(dir, base, files)
  git(dir, "checkout", "--detach", base)
  head = commit(dir, files)
  tree = git(dir, "rev-parse", "#{head}^{tree}")
  merge = git(dir, "commit-tree", tree, "-p", base, "-p", head, "-m", "candidate merge")
  git(dir, "checkout", "--detach", merge)
  { "GITHUB_EVENT_NAME" => "pull_request", "GITHUB_REF" => "refs/pull/42/merge",
    "GITHUB_SHA" => merge, "CI_PR_NUMBER" => "42", "CI_PR_BASE" => base, "CI_PR_HEAD" => head }
end

PLAYS = { "plan" => "get_sybers.pull_request.plan_gate", "release_preflight" => "get_sybers.release.check_release" }.freeze
# The inventories of the installed collections, as the workflows name them.
def inventories(env) = %w[pull_request release].flat_map { |name| ["-i", File.join(env.fetch("ANSIBLE_COLLECTIONS_PATH"), "ansible_collections/get_sybers", name, "inventory")] }
def play(work, entry, env, failure: nil, args: ["-v"])
  out, err, status = Open3.capture3(env, "ansible-playbook", *args, *inventories(env),
                                  PLAYS.fetch(entry), chdir: work)
  if failure
    raise "expected #{failure.inspect} to fail:\n#{out}#{err}" if status.success? || !out.include?(failure)
  elsif !status.success?
    raise "#{entry} failed:\n#{out}#{err}"
  end
  out
end

# `untested` is what the plan has to say no CI job runs: pairs of a path and the reason.
def plan(work, env, expected, repeat: false, untested: [])
  output = File.join(work, "output")
  FileUtils.rm_f(output)
  env = env.merge("GITHUB_OUTPUT" => output)
  out = play(work, "plan", env)
  raise "missing PR localhost inventory target:\n#{out}" if env["CI_PR_NUMBER"] == "42" && !out.include?("[pr-42]")
  written = File.read(output).lines
  raise "expected run=#{expected}:\n#{out}" unless written.size == 2 && written[0] == "run=#{expected}\n"
  listed = JSON.parse(written[1][/\Auntested=(.*)\n\z/, 1])
  raise "expected #{untested.inspect} as not run by CI, got #{listed.inspect}:\n#{out}" unless listed == untested.map { |path, why| { "path" => path, "why" => why } }
  return unless repeat

  out = play(work, "plan", env)
  recap = out.split("PLAY RECAP").last
  raise "planner was not idempotent:\n#{out}" unless recap.scan(/changed=(\d+)/).flatten == %w[0 0]
end

def load_yaml(path) = YAML.safe_load_file(File.join(ROOT, path))

def run!(env, *cmd, chdir:)
  out, err, status = Open3.capture3(env, *cmd, chdir: chdir)
  raise "#{cmd.join(' ')} failed:\n#{out}#{err}" unless status.success?
  out
end

# Only the BalrogsGate controller uses a release tag; other sources use full SHAs.
def github_pinned!(path, manifest)
  Array(manifest["collections"]).each do |dep|
    pin = dep["name"] == HUB_COLLECTION ? /\Av(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)\z/ : SHA
    raise "#{path}: #{dep['name']} must be a pinned git+https://github.com source" unless
      dep["type"] == "git" && dep["name"].to_s.match?(GITHUB) && dep["version"].to_s.match?(pin)
  end
  Array(manifest["roles"]).each do |dep|
    raise "#{path}: role #{dep['name']} must be a git+https://github.com source at a full SHA" unless
      dep["name"].to_s.match?(/\A[a-z0-9_.]+\z/) && dep["src"].to_s.match?(/\Agit\+https:\/\/github\.com\/[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+\.git\z/) &&
      dep["version"].to_s.match?(SHA)
  end
end

collections = "ansible_collections/get_sybers"
template_text = File.read(File.join(ROOT, "templates/ci-deployment/requirements.yml"))
release_tag = "v1.2.3"
caller_manifest = template_text.sub("version: REPLACE_WITH_BALROGSGATE_VERSION", "version: #{release_tag}")
template = YAML.safe_load(caller_manifest)
github_pinned!("caller template", template)
raise "caller template must pin the BalrogsGate collection" unless template["collections"].count { |dep| dep["name"] == HUB_COLLECTION } == 1
raise "caller pip pins drifted from the collection" unless
  File.read(File.join(ROOT, "templates/ci-deployment/requirements.txt")) == File.read(File.join(ROOT, collections, "pull_request/requirements.txt"))

manifest_steps = {}
{ "reusable-changes.yml" => "plan", "reusable-release.yml" => "lint", "reusable-rules.yml" => "rules" }.each do |file, job|
  steps = load_yaml(".github/workflows/#{file}").dig("jobs", job, "steps")
  check = steps.find { |step| step["name"] == "Require GitHub pins in the Ansible manifest" }
  install = steps.find { |step| step["name"] == "Install the controller from its GitHub manifest" }
  cleanup = steps.find { |step| step["name"] == "Remove the Ansible controller" }
  raise "#{file}: manifest must be validated then installed" unless check && install && steps.index(check) < steps.index(install)
  raise "#{file}: install must use only the manifest and no Galaxy server" unless
    install["run"].include?("ansible-galaxy collection install --offline -r requirements.yml") &&
    install["run"].include?("ansible-galaxy role install --no-deps -r requirements.yml")
  raise "#{file}: controller must be removed after every run" unless cleanup && cleanup["if"].start_with?("always()") && cleanup["run"].include?("$RUNNER_TEMP/ansible")
  manifest_steps[file] = check["run"]
end
raise "manifest checks differ between workflows" unless manifest_steps.values.uniq.size == 1

# The controller runs with a fixed, cache-free runtime and receives secrets only through vault.
runtime = {
  "ANSIBLE_GATHERING" => "explicit", "ANSIBLE_CACHE_PLUGIN" => "memory", "ANSIBLE_RETRY_FILES_ENABLED" => "false",
  "ANSIBLE_NO_TARGET_SYSLOG" => "true", "ANSIBLE_DISPLAY_OK_HOSTS" => "false", "ANSIBLE_DISPLAY_SKIPPED_HOSTS" => "false",
  "VAULT_PASSWORD" => "${{ secrets.ANSIBLE_VAULT_PASSWORD }}",
}
{ "reusable-changes.yml" => ["plan", "Decide with Ansible"], "reusable-release.yml" => ["lint", "Check release prerequisites with Ansible"] }.each do |file, (job, name)|
  workflow = load_yaml(".github/workflows/#{file}")
  step = workflow.dig("jobs", job, "steps").find { |item| item["name"] == name }
  raise "#{file}: controller must not load a checkout's ansible.cfg" unless step["working-directory"] == "${{ runner.temp }}/ansible"
  runtime.each { |key, value| raise "#{file}: #{key} must be #{value}" unless step.dig("env", key) == value }
  raise "#{file}: vault file must come from the trusted manifest directory" unless step.dig("env", "CI_VAULT_FILE").end_with?(".github/ci-deployment/vault.yml")
  raise "#{file}: vault password must reach Ansible only as a 0600 file" unless
    step["run"].include?("(umask 077 && printf '%s' \"$VAULT_PASSWORD\" > \"$ANSIBLE_HOME/vault-pass\")") &&
    step["run"].include?("unset VAULT_PASSWORD") && !step["run"].include?("-e ")
  raise "#{file}: vault password secret must be optional" unless
    (workflow["on"] || workflow[true]).dig("workflow_call", "secrets", "ANSIBLE_VAULT_PASSWORD", "required") == false
end
yq_expr = manifest_steps.values.first[/yq -e '(.*)' requirements\.yml/m, 1] or raise "missing yq manifest check"
Dir.mktmpdir("ci-manifest-") do |dir|
  check = lambda do |text|
    File.write(File.join(dir, "requirements.yml"), text)
    _, _, status = Open3.capture3("yq", "-e", yq_expr, "requirements.yml", chdir: dir)
    status.success?
  end
  good = caller_manifest
  raise "workflow rejected the caller template" unless check.call(good)
  # One entry more in the list of collections.
  beside = ->(entry) { good.sub("version: #{release_tag}\n", "version: #{release_tag}\n#{entry}") }
  role = "\n  - name: demo\n    src: git+https://github.com/example/demo.git\n    version: #{'b' * 40}\n"
  raise "workflow rejected a GitHub role" unless check.call(good.sub("roles: []\n", "roles:#{role}"))
  {
    "controller branch" => good.sub("version: #{release_tag}", "version: main"),
    "controller rolling tag" => good.sub("version: #{release_tag}", "version: v1"),
    "controller commit pin" => good.sub("version: #{release_tag}", "version: #{'a' * 64}"),
    "third-party tag" => beside.call("  - name: git+https://github.com/example/demo.git\n    type: git\n    version: #{release_tag}\n"),
    "Galaxy collection" => beside.call("  - name: community.general\n    version: 10.0.0\n"),
    "non-GitHub collection" => beside.call("  - name: git+https://gitlab.com/a/b.git\n    type: git\n    version: #{'a' * 40}\n"),
    "Galaxy role" => good.sub("roles: []\n", "roles:\n  - name: geerlingguy.docker\n    version: 7.0.0\n"),
    "missing BalrogsGate collection" => "---\ncollections: []\nroles: []\n",
  }.each do |name, text|
    raise "the test changes nothing about #{name}" if text == good
    raise "workflow accepted #{name}" if check.call(text)
  end
  raise "workflow rejected a collection at its commit" unless check.call(beside.call("  - name: git+https://github.com/example/demo.git\n    type: git\n    version: #{'a' * 40}\n"))
end

workflow = load_yaml(".github/workflows/reusable-changes.yml").dig("jobs", "plan")
controller = workflow.fetch("steps").find { |step| step["name"] == "Checkout the reviewed controller" }
raise "controller must not use PR source" unless controller.dig("with", "ref").include?("pull_request.base.sha")
raise "controller credentials must not persist" unless controller.dig("with", "persist-credentials") == false
raise "Ansible caller must opt into the planner" unless load_yaml("templates/ci-ansible.yml").dig("jobs", "changes", "with", "ansible-plan")
raise "release caller must opt into preflight" unless load_yaml("templates/release.yml").dig("jobs", "release", "with", "ansible-preflight")
release_lint = load_yaml(".github/workflows/reusable-release.yml").dig("jobs", "lint")
steps = release_lint.fetch("steps").map { |step| step["name"] }
order = ["Require the tagged commit on main", "Install pinned Ansible", "Require GitHub pins in the Ansible manifest",
         "Install the controller from its GitHub manifest", "Check release prerequisites with Ansible", "Project lint"]
positions = order.map { |name| steps.index(name) }
raise "preflight ran outside the release trust boundary" unless positions.none?(&:nil?) && positions == positions.sort
# The boundary is a step that fails, never a condition that skips: a skipped release ends without a failure.
guard = release_lint.fetch("steps").first
raise "a staged release must not be skipped: its first job takes no condition" if release_lint.key?("if")
raise "the first step of a staged release must be its guard, before any checkout" unless
  guard["name"] == "Require a v tag, and a pushed one for the preflight" && !guard.key?("uses") &&
  guard["env"] == { "REF" => "${{ github.ref }}", "EVENT" => "${{ github.event_name }}", "PREFLIGHT" => "${{ inputs.ansible-preflight }}" }
{ ["refs/tags/v1.2.3", "push", "true"] => nil, ["refs/tags/v1.2.3", "push", "false"] => nil, ["refs/tags/v1.2.3", "release", "false"] => nil,
  ["refs/heads/main", "push", "false"] => "A staged release runs for a v tag. This run is for refs/heads/main",
  ["refs/heads/main", "workflow_dispatch", "true"] => "A staged release runs for a v tag.",
  ["refs/tags/1.2.3", "push", "true"] => "A staged release runs for a v tag.",
  ["refs/tags/v1.2.3", "workflow_dispatch", "true"] => "The release preflight runs for a pushed tag. This run was started by workflow_dispatch",
  ["refs/tags/v1.2.3", "release", "true"] => "The release preflight runs for a pushed tag." }.each do |(ref, event, preflight), refusal|
  out, err, status = Open3.capture3({ "REF" => ref, "EVENT" => event, "PREFLIGHT" => preflight }, "bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", guard.fetch("run"))
  raise "a release for #{ref} started by #{event} must #{refusal ? 'fail' : 'run'}: #{out}#{err}" unless status.success? == refusal.nil?
  raise "the refusal must be said: #{out}" unless refusal.nil? || out.include?("::error::#{refusal}")
end

work = File.join(ROOT, ".ansible-integration-#{SecureRandom.hex(6)}")
# Ansible opens a socket in its temporary folder, and the path of a socket may have 107 characters.
short = Dir.mktmpdir("ci-")
at_exit { FileUtils.rm_rf(short) }
Dir.mkdir(work, 0o700)
begin
  candidate = File.join(work, "candidate")
  Dir.mkdir(candidate)
  git(candidate, "init", "--quiet")
  git(candidate, "config", "user.name", "CI test")
  git(candidate, "config", "user.email", "ci-test@example.invalid")
  # Pull the controller and a role through a git manifest, as CI does from GitHub.
  galaxy_env = { "ANSIBLE_HOME" => File.join(work, "ansible"), "TMPDIR" => short }
  hub = File.join(work, "hub")
  FileUtils.mkdir_p(hub)
  FileUtils.cp_r(File.join(ROOT, "ansible_collections"), hub)
  FileUtils.rm_rf(Dir.glob(File.join(hub, collections, "*/{.ansible,.tox,tests/output}")))
  role = File.join(work, "role")
  [hub, role].each do |dir|
    git(work, "init", "--quiet", dir)
    git(dir, "config", "user.name", "CI test")
    git(dir, "config", "user.email", "ci-test@example.invalid")
  end
  commit(hub, {})
  git(hub, "tag", release_tag)
  # A newer default-branch commit must not replace the pinned release.
  git(hub, "rm", "-q", "#{collections}/pull_request/playbooks/plan_gate.yml")
  commit(hub, {})
  role_sha = commit(role, { "meta/main.yml" => "---\ngalaxy_info:\n  author: CI test\n  description: fixture\n  license: MIT\n" \
                                                "  min_ansible_version: \"2.19\"\n  platforms: []\ndependencies:\n  - unvalidated_dependency\n",
                            "tasks/main.yml" => "---\n- name: Fixture | Report\n  ansible.builtin.debug:\n    msg: fixture\n" })
  manifest = File.join(work, "requirements.yml")
  File.write(manifest, caller_manifest.sub("git+https://github.com/Get-Sybers/BalrogsGate.git", "git+file://#{hub}/.git")
                                      .sub("roles: []\n", "roles:\n  - name: fixture_role\n    src: git+file://#{role}/.git\n    version: #{role_sha}\n"))
  installed = File.join(work, "installed")
  2.times do
    run!(galaxy_env, "ansible-galaxy", "collection", "install", "--offline", "-r", manifest, "-p", File.join(installed, "collections"), chdir: work)
    run!(galaxy_env, "ansible-galaxy", "role", "install", "--no-deps", "-r", manifest, "-p", File.join(installed, "roles"), chdir: work)
  end
  raise "manifest role was not installed" unless File.exist?(File.join(installed, "roles/fixture_role/tasks/main.yml"))
  raise "unvalidated role dependency was installed" if File.exist?(File.join(installed, "roles/unvalidated_dependency"))
  there = Dir.glob(File.join(installed, "collections", collections, "*/MANIFEST.json")).map { |file| file.split("/")[-2] }.sort
  raise "the one entry of the manifest installs every collection: #{there}" unless there == %w[merge pre_commit pull_request release]

  common = { "ANSIBLE_COLLECTIONS_PATH" => File.join(installed, "collections"), "ANSIBLE_COLLECTIONS_SCAN_SYS_PATH" => "false",
             "ANSIBLE_ROLES_PATH" => File.join(installed, "roles"),
             "ANSIBLE_HOME" => File.join(work, "ansible"), "ANSIBLE_REMOTE_TEMP" => File.join(work, "remote"),
             "TMPDIR" => short, "CI_SOURCE" => candidate,
             "CI_PLAN_PATHS" => "", "CI_PLAN_NOT_NEEDED" => "", "CI_PLAN_NOT_RUN" => "", "CI_BEFORE" => "", "CI_PR_NUMBER" => "" }
  imports = File.join(work, "imports.yml")
  File.write(imports, <<~YAML)
    ---
    - ansible.builtin.import_playbook: get_sybers.pull_request.plan_gate
    - ansible.builtin.import_playbook: get_sybers.release.check_release
  YAML
  out, err, status = Open3.capture3(common, "ansible-playbook", "--syntax-check", "-i", "localhost,", imports, chdir: work)
  raise "FQCN imports failed:\n#{out}#{err}" unless status.success?

  adapters = %w[build deploy lint test].to_h { |name| [".github/scripts/#{name}.sh", "test fixture; do not execute\n"] }
  base = commit(candidate, adapters.merge("src/base.go" => "base\n"))
  git(candidate, "update-ref", "refs/remotes/origin/main", base)

  # What a narrowed gate does not depend on in this fixture: the base commit's adapters and source.
  rest = ".github/scripts/*\nsrc/*"
  docs = merge_candidate(candidate, base, { "README.md" => "docs\n", "docs/new guide.txt" => "guide\n", ".typos.toml" => "[default]\n",
                                                  ".github/lychee.toml" => "offline = true\n" })
  plan(work, common.merge(docs), false, repeat: true)
  plan(work, common.merge(docs).merge("CI_PLAN_PATHS" => "docs/*", "CI_PLAN_NOT_NEEDED" => rest), true)

  code = merge_candidate(candidate, base, { "src/deep/change.go" => "change\n", "docs/line\nbreak" => "guide\n" })
  plan(work, common.merge(code), true)
  plan(work, common.merge(code).merge("CI_PLAN_NOT_NEEDED" => "  src/*  \n\n*.cfg\n"), false) # The caller set it aside, in so many words.
  plan(work, common.merge(code).merge("CI_PLAN_PATHS" => "  *.go  \nconfig?.ini", "CI_PLAN_NOT_NEEDED" => ".github/scripts/*"), true)
  plan(work, common.merge(code).merge("CI_PLAN_PATHS" => "*.rb\n", "CI_PLAN_NOT_NEEDED" => rest), false)

  # The case that used to answer "not needed": files the gate was never told about.
  # The plan fails on every event, names each one and writes no decision.
  untold = common.merge("CI_PLAN_PATHS" => "*.rb\n", "GITHUB_OUTPUT" => File.join(work, "untold-output"))
  # What the plan says of the files it cannot place, taken from the run's own error.
  named = ->(out) { out[/Action failed: (No rule places .*?not-needed if it does not\.)/m, 1] or raise "no such failure:\n#{out}" }
  said = named.call(play(work, "plan", untold.merge(code), failure: "No rule places 6 tracked file(s)"))
  raise "every file with no rule must be named: #{said}" unless
    %w[src/base.go src/deep/change.go .github/scripts/build.sh .github/scripts/deploy.sh .github/scripts/lint.sh .github/scripts/test.sh].all? { |file| said.include?(%("#{file}")) }
  raise "a file that is documentation needs no rule: #{said}" if said.include?("docs/line")
  said = named.call(play(work, "plan", untold.merge(code).merge("CI_PLAN_NOT_NEEDED" => ".github/scripts/*"), failure: "No rule places 2 tracked file(s)"))
  raise "a file the caller placed was named: #{said}" if said.include?(".github/scripts/")
  raise "a plan with an unplaced file wrote a decision" if File.exist?(untold.fetch("GITHUB_OUTPUT"))
  play(work, "plan", untold.merge(code).merge("CI_PLAN_NOT_NEEDED" => "src/[a-z]*"), failure: "only literal, * or ? pattern characters")

  # A gate that runs proves nothing about a file it cannot run: on a pull request the plan names those,
  # in the caller's words, and only there.
  cannot = "src/deep/*   nothing here can run it  \n\ndocs/line?break\n"
  plan(work, common.merge(code).merge("CI_PLAN_NOT_RUN" => cannot), true,
       untested: [["docs/line\nbreak", "the caller lists it as a file no CI job runs"], ["src/deep/change.go", "nothing here can run it"]])
  plan(work, common.merge(code).merge("CI_PLAN_NOT_RUN" => "src/* the first\nsrc/deep/* the second"), true, untested: [["src/deep/change.go", "the first"]])
  # The gate is not let off for such a file, and with paths set it has its rule.
  plan(work, common.merge(code).merge("CI_PLAN_PATHS" => "*.rb", "CI_PLAN_NOT_NEEDED" => ".github/scripts/*", "CI_PLAN_NOT_RUN" => "src/* #{cannot.split.first}"), true,
       untested: [["src/deep/change.go", "src/deep/*"]])
  play(work, "plan", common.merge(code).merge("CI_PLAN_NOT_RUN" => "src/[a-z]* why", "GITHUB_OUTPUT" => File.join(work, "untold-output")),
       failure: "A pattern in not-run holds only literal, * or ? characters.")

  # A workflow that does not start on a pull request is not run by one; a reusable one is the caller's to list.
  workflows = merge_candidate(candidate, base, {
    ".github/workflows/release.yml" => "on:\n  push:\n    tags:\n      - v*\n", ".github/workflows/one.yaml" => "on: push\n",
    ".github/workflows/links.yml" => "\"on\":\n  workflow_dispatch:\n  schedule:\n    - cron: \"1 1 * * *\"\n",
    ".github/workflows/list.yml" => "on: [push, pull_request]\n", ".github/workflows/ci.yml" => "on:\n  pull_request:\n  push:\n",
    ".github/workflows/reusable-x.yml" => "on:\n  workflow_call:\n", ".github/workflows/none.yml" => "name: x\n", ".github/workflows/notes.md" => "# notes\n"
  })
  starts = [[".github/workflows/links.yml", "it starts on schedule workflow_dispatch and not on a pull request"],
            [".github/workflows/none.yml", "it starts on nothing and not on a pull request"],
            [".github/workflows/one.yaml", "it starts on push and not on a pull request"],
            [".github/workflows/release.yml", "it starts on push and not on a pull request"]]
  plan(work, common.merge(workflows), true, untested: starts)
  plan(work, common.merge(workflows).merge("CI_PLAN_NOT_RUN" => ".github/workflows/reusable-x.yml no job here calls it\n.github/workflows/links.yml the nightly check"), true,
       untested: [[".github/workflows/links.yml", "the nightly check"]] + starts.drop(1) + [[".github/workflows/reusable-x.yml", "no job here calls it"]])
  broken = merge_candidate(candidate, base, { ".github/workflows/broken.yml" => "on: [\n" })
  play(work, "plan", common.merge(broken).merge("GITHUB_OUTPUT" => File.join(work, "untold-output")), failure: "A changed workflow cannot be read as YAML")
  raise "a plan that could not read a workflow wrote a decision" if File.exist?(File.join(work, "untold-output"))
  removed = merge_candidate(candidate, workflows.fetch("GITHUB_SHA"), { ".github/workflows/release.yml" => nil })
  plan(work, common.merge(removed), true) # A workflow that is gone has nothing left to run.
  git(candidate, "checkout", "--detach", code.fetch("GITHUB_SHA"))

  # A file that is removed needs no rule any more, and its removal runs the gate.
  gone = merge_candidate(candidate, base, { "src/base.go" => nil })
  plan(work, common.merge(gone).merge("CI_PLAN_PATHS" => "*.rb", "CI_PLAN_NOT_NEEDED" => ".github/scripts/*"), true)
  git(candidate, "checkout", "--detach", code.fetch("GITHUB_SHA"))

  pr_output = File.join(work, "invalid-output")
  play(work, "plan", common.merge(code).merge("CI_PR_HEAD" => base, "GITHUB_OUTPUT" => pr_output),
       failure: "Candidate checkout does not match")
  raise "invalid PR wrote a planner decision" if File.exist?(pr_output)

  %w[.github/workflows/readme.md .github/ci-deployment/readme.md].each do |path|
    ci_file = merge_candidate(candidate, base, { path => "CI data\n" })
    plan(work, common.merge(ci_file).merge("CI_PLAN_PATHS" => "*.rb", "CI_PLAN_NOT_NEEDED" => rest), true)
  end

  push = common.merge("GITHUB_EVENT_NAME" => "push", "GITHUB_REF" => "refs/heads/main", "GITHUB_SHA" => docs.fetch("GITHUB_SHA"))
  git(candidate, "checkout", "--detach", docs.fetch("GITHUB_SHA"))
  plan(work, push.merge("CI_BEFORE" => base), false)
  plan(work, push.merge("CI_BEFORE" => "f" * 40), true)
  plan(work, push.merge("GITHUB_EVENT_NAME" => "merge_group"), true)
  # The rules are held to on every event, not only on a pull request.
  [push.merge("CI_BEFORE" => base), push.merge("GITHUB_EVENT_NAME" => "merge_group"), push.merge("GITHUB_EVENT_NAME" => "schedule")].each do |event|
    play(work, "plan", event.merge("CI_PLAN_PATHS" => "*.rb", "GITHUB_OUTPUT" => File.join(work, "event-output")), failure: "No rule places 5 tracked file(s)")
    raise "a plan with an unplaced file wrote a decision on #{event['GITHUB_EVENT_NAME']}" if File.exist?(File.join(work, "event-output"))
    plan(work, event.merge("CI_PLAN_PATHS" => "*.rb", "CI_PLAN_NOT_NEEDED" => rest), event["GITHUB_EVENT_NAME"] != "push")
    # Only a pull request has checks that could be misread: nothing is listed on any other event.
    plan(work, event.merge("CI_PLAN_NOT_RUN" => "docs/* a guide nothing runs\nREADME.md nothing runs it"), event["GITHUB_EVENT_NAME"] != "push")
  end

  # Sensitive inputs: vault-encrypted, never logged, and a plaintext file is refused.
  planted = "s3cret-#{SecureRandom.hex(8)}"
  password = File.join(work, "vault-pass")
  File.write(password, SecureRandom.hex(16), perm: 0o600)
  vault = File.join(work, "vault.yml")
  File.write(vault, "---\ndeploy_token: #{planted}\n")
  plain = docs.merge("CI_VAULT_FILE" => vault)
  play(work, "plan", common.merge(plain).merge("GITHUB_OUTPUT" => File.join(work, "plain-output")),
       failure: "must be a regular file encrypted with ansible-vault")
  run!(galaxy_env, "ansible-vault", "encrypt", "--vault-password-file", password, vault, chdir: work)
  raise "vault file was not encrypted" if File.read(vault).include?(planted)
  git(candidate, "checkout", "--detach", docs.fetch("GITHUB_SHA"))
  out = play(work, "plan", common.merge(plain).merge("GITHUB_OUTPUT" => File.join(work, "vault-output")), args: ["-vvv"])
  raise "a vault secret reached the log" if out.include?(planted)
  raise "vault run changed the decision" unless File.read(File.join(work, "vault-output")) == "run=false\nuntested=[]\n"
  trusted = push.merge("CI_BEFORE" => base, "CI_VAULT_FILE" => vault, "GITHUB_OUTPUT" => File.join(work, "trusted-output"))
  out = play(work, "plan", trusted, args: ["-vvv", "--vault-password-file", password])
  raise "a vault secret reached the log" if out.include?(planted)
  play(work, "plan", trusted, failure: "could not be decrypted or parsed")
  File.write(password, "wrong")
  play(work, "plan", trusted,
       failure: "could not be decrypted or parsed", args: ["--vault-password-file", password])

  # SHA-256 repositories (such as BalrogsGate) use 64-character object IDs.
  wide = File.join(work, "sha256")
  git(work, "init", "--quiet", "--object-format=sha256", wide)
  git(wide, "config", "user.name", "CI test")
  git(wide, "config", "user.email", "ci-test@example.invalid")
  wide_base = commit(wide, { "src/base.go" => "base\n" })
  raise "fixture is not SHA-256" unless wide_base.length == 64
  wide_env = common.merge("CI_SOURCE" => wide)
  plan(work, wide_env.merge(merge_candidate(wide, wide_base, { "README.md" => "docs\n" })), false)
  plan(work, wide_env.merge(merge_candidate(wide, wide_base, { "src/x.go" => "x\n" })), true)
  git(candidate, "checkout", "--detach", docs.fetch("GITHUB_SHA"))

  release = push.merge("GITHUB_REF" => "refs/tags/v1.0.0", "GITHUB_REF_PROTECTED" => "true", "CI_RELEASE_ARTIFACT" => "dist/")
  git(candidate, "tag", "v1.0.0", docs.fetch("GITHUB_SHA"))
  play(work, "release_preflight", release, failure: "Verify the tag is reachable from origin main")
  play(work, "release_preflight", common.merge(docs).merge("GITHUB_REF_PROTECTED" => "true", "CI_RELEASE_ARTIFACT" => "dist/"),
       failure: "A staged release needs a protected v-tag push")
  git(candidate, "checkout", "--detach", base)
  release["GITHUB_SHA"] = base
  play(work, "release_preflight", release, failure: "The local release tag does not point to the event commit")
  git(candidate, "tag", "-f", "-m", "annotated release", "v1.0.0", base)
  play(work, "release_preflight", release.merge("GITHUB_REF_PROTECTED" => "false"), failure: "A staged release needs a protected v-tag push")
  2.times do
    out = play(work, "release_preflight", release)
    raise "preflight was not read-only:\n#{out}" unless out.split("PLAY RECAP").last.scan(/changed=(\d+)/).flatten == %w[0 0]
  end
  FileUtils.rm_f(File.join(candidate, ".github/scripts/deploy.sh"))
  play(work, "release_preflight", release, failure: "Missing, symlinked or unreadable staged release adapter")
  File.rename(File.join(candidate, ".github/scripts"), File.join(candidate, "adapter-copy"))
  File.symlink("../adapter-copy", File.join(candidate, ".github/scripts"))
  play(work, "release_preflight", release, failure: "Missing, symlinked or inaccessible staged release adapter directory")
ensure
  FileUtils.rm_rf(work)
end
puts "ansible deployment: ok"
