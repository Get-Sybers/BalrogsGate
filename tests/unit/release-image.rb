# reusable-release-image.yml releases only after the owner said yes to that very run, from the default branch, once for each
# version, and exactly the digest it scanned. The steps run here against stand-ins.
require "digest"
require "fileutils"
require "json"
require "open3"
require "tmpdir"
require "yaml"

ROOT = File.expand_path("../..", __dir__)
WORKFLOW = YAML.safe_load_file(File.join(ROOT, ".github/workflows/reusable-release-image.yml"))
JOBS = WORKFLOW.fetch("jobs")
# What asks the owner of a private repository, in an issue: a workflow of its own, which the caller runs behind that one.
ASKING = YAML.safe_load_file(File.join(ROOT, ".github/workflows/reusable-release-ask.yml"))
ALL = JOBS.merge(ASKING.fetch("jobs")).freeze
INPUTS = (WORKFLOW["on"] || WORKFLOW[true]).dig("workflow_call", "inputs")

def fail!(message) = raise(message)
def steps(job) = ALL.fetch(job).fetch("steps")
def step(job, name) = steps(job).find { |item| item["name"] == name } || fail!("#{job}: no step #{name}")
def script(job, name) = step(job, name).fetch("run")
def index(job, name) = steps(job).index { |item| item["name"] == name } || fail!("#{job}: no step #{name}")

# Shape. Each job says what it may do, and nothing is granted beside that: a caller sees in the file what it hands out, and a
# public one hands out no right to write issues.
[WORKFLOW, ASKING].each { |flow| fail!("a workflow takes every permission away at the top") unless flow["permissions"] == {} }
{ "ready" => { "actions" => "read", "contents" => "read", "packages" => "read" }, "build" => { "contents" => "read", "packages" => "read" },
  "publish" => { "actions" => "read", "contents" => "write", "packages" => "write", "id-token" => "write", "attestations" => "write" },
  "ask" => { "contents" => "read", "issues" => "write" }, "answer" => { "issues" => "write" } }.each do |job, permissions|
  fail!("#{job}: permissions must be #{permissions.inspect}") unless ALL.fetch(job)["permissions"] == permissions
end
fail!("a job that writes issues may run nothing of the caller's") if %w[ask answer].any? { |job| steps(job).any? { |item| item["uses"] } }
fail!("there are jobs this test does not know") unless JOBS.keys == %w[ready build publish] && ASKING["jobs"].keys == %w[ask answer]
ALL.each { |id, job| job.fetch("steps").each { |item| fail!("#{id}: #{item['name']}: an expression must reach a script through env") if item["run"].to_s.include?("${{") } }
fail!("publish must not check the caller's files out or build") if steps("publish").any? { |item| item["uses"].to_s.match?(/checkout|build-push/) || item["run"].to_s.match?(/bake|ansible/) }
{ "image" => "", "template" => "", "version-arg" => "", "latest" => false }.each { |name, default| fail!("#{name} must be off by default") unless INPUTS.dig(name, "default") == default }

# Nobody can call this without the question: the environment is fixed, stands on the one job that writes, and the only
# way round it is a private repository, where the run ends with a question of its own.
fail!("the environment may be no input") if INPUTS.keys.grep(/environment|approv|ask/).any? || WORKFLOW.dig("env", "ENVIRONMENT") != "release"
fail!("GitHub must ask before the first write, and once") unless
  JOBS.dig("publish", "environment") == "${{ !github.event.repository.private && 'release' || '' }}" && JOBS.none? { |id, job| id != "publish" && job.key?("environment") }
fail!("somebody writes before the question") if JOBS.except("publish").values.any? { |job| job["permissions"].value?("write") }
fail!("the answer must be read before anything else of the job") unless index("publish", "The owner said yes to this run").zero?
fail!("the build must wait for the refusals and be for a release alone") unless JOBS.dig("build", "needs") == ["ready"] && JOBS.dig("build", "if") == "needs.ready.outputs.next == 'release'"
fail!("publishing must wait for the scan, and hang on nothing else") unless JOBS.dig("publish", "needs") == %w[ready build] && !JOBS["publish"].key?("if")
GIVEN = "fromJSON(inputs.release)".freeze
fail!("the owner is asked for a private repository alone, and only once everything that can be refused has been") unless ALL.dig("ask", "if") == "#{GIVEN}.result == 'success' && #{GIVEN}.outputs.next == 'ask'"
# What the first workflow says is what the second takes, by the same names.
given = (WORKFLOW["on"] || WORKFLOW[true]).dig("workflow_call", "outputs").transform_values { |output| output["value"] }
fail!("the release has to say what the asking takes: #{given}") unless given == %w[next kind name latest image version].to_h { |item| [item, "${{ jobs.ready.outputs.#{item} }}"] }
  .merge("digest" => "${{ jobs.build.outputs.digest }}", "published" => "${{ jobs.publish.outputs.published }}") && given.keys.first(6).all? { |item| JOBS.dig("ready", "outputs").key?(item) }
fail!("an issue would be told of a release that did not get to its end") unless JOBS.dig("publish", "outputs") == { "published" => "${{ steps.tagged.outcome }}" } && steps("publish").last["id"] == "tagged"
asked_for = %w[ask answer].flat_map { |job| steps(job).flat_map { |item| item["env"].values.filter_map { |value| value.to_s[/#{Regexp.escape(GIVEN)}\.outputs\.(\w+)/, 1] } } }.uniq
fail!("the asking takes what nobody gives: #{asked_for - given.keys}") unless (asked_for - given.keys).empty? && (ASKING["on"] || ASKING[true]).dig("workflow_call", "inputs").transform_values { |input| input["required"] } == { "release" => true }
fail!("only the owner's comment on a question of ours is looked at") unless JOBS.dig("ready", "if").split.join(" ") ==
  "github.event_name != 'issue_comment' || (github.event.comment.user.login == github.repository_owner && github.event.issue.user.login == 'github-actions[bot]' && " \
  "github.event.issue.state == 'open' && contains(github.event.issue.body, '<!-- balrogsgate release {'))"
settings = "Nobody but the owner can approve"
fail!("the settings of the environment must be read for every release GitHub asks about") unless step("ready", settings)["if"] == "(steps.what.outputs.next == 'release' || steps.what.outputs.next == 'rehearsal') && !github.event.repository.private"
["Log in to the registry", "Refuse a version that is published already"].each { |item| fail!("#{item}: a pull request names no image") unless step("ready", item)["if"] == "steps.image.outputs.image != ''" }

def run_step(body, env, tools: {}, files: {}, chdir: ".")
  Dir.mktmpdir("release-image-") do |dir|
    repo, bin, output, calls = %w[repo bin output calls].map { |name| File.join(dir, name) }
    FileUtils.mkdir_p([repo, bin])
    [output, calls].each { |file| File.write(file, "") }
    files.each do |path, text|
      FileUtils.mkdir_p(File.join(repo, File.dirname(path)))
      File.binwrite(File.join(repo, path), text)
    end
    tools.each do |name, text|
      File.write(File.join(bin, name), "#!/usr/bin/env bash\nprintf '%s\\n' \"$*\" >> #{calls}\n#{text}\n")
      File.chmod(0o755, File.join(bin, name))
    end
    full = { "PATH" => "#{bin}:#{ENV.fetch('PATH')}", "GITHUB_OUTPUT" => output, "GITHUB_STEP_SUMMARY" => File::NULL, "RUNNER_TEMP" => dir, "REGISTRY" => "ghcr.io", "ENVIRONMENT" => "release",
             "GITHUB_REPOSITORY" => "Owner/Repo", "GITHUB_REPOSITORY_OWNER" => "Owner", "GITHUB_REF" => "refs/heads/main", "GITHUB_SHA" => "abc1234567", "GITHUB_RUN_ID" => "7", "GITHUB_RUN_ATTEMPT" => "1",
             "GITHUB_SERVER_URL" => "https://github.com" }.merge(env)
    out, err, status = Open3.capture3(full, "bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", body, chdir: File.join(repo, chdir))
    left = Dir[File.join(dir, "{question.md,repo/**/*.json}")].to_h { |path| [File.basename(path), File.read(path)] }
    left.merge!(Dir[File.join(dir, "{release,platforms}/**/*")].select { |path| File.file?(path) }.to_h { |path| [path.delete_prefix("#{dir}/"), File.binread(path)] })
    { ok: status.success?, written: File.read(output).lines.to_h { |line| line.chomp.split("=", 2) }, calls: File.read(calls).lines.map { |line| line.chomp.gsub(dir, "TEMP") }, out: (out + err).gsub(dir, "TEMP"), left: left }
  end
end
def refused!(what, result, message) = (fail!("#{what} was let through, or for another reason refused: #{result}") if result[:ok] || !result[:written].empty? || !result[:out].include?(message))

# What may start a release: the default branch alone, and a comment only in a private repository. A pull request is let in to have its caller checked.
start = ->(env) { run_step(script("ready", "What may start a release"), { "EVENT" => "workflow_dispatch", "DEFAULT_BRANCH" => "main", "PRIVATE" => "false" }.merge(env)) }
[{}, { "PRIVATE" => "true" }, { "EVENT" => "issue_comment", "PRIVATE" => "true" }, { "EVENT" => "schedule" }, { "EVENT" => "pull_request", "GITHUB_REF" => "refs/pull/7/merge" }].each { |env| fail!("start: #{env} was refused: #{start.call(env)}") unless start.call(env)[:ok] }
{ { "EVENT" => "pull_request_target" } => "pull request", { "EVENT" => "merge_group" } => "merge queue",
  { "EVENT" => "issue_comment" } => "A comment releases nothing", { "PRIVATE" => "" } => "whether this repository is private",
  { "GITHUB_REF" => "refs/heads/topic" } => "from the default branch", { "GITHUB_REF" => "refs/tags/main" } => "from the default branch",
  { "GITHUB_REF" => "refs/heads/", "DEFAULT_BRANCH" => "" } => "from the default branch" }.each { |env, message| refused!("start: #{env}", start.call(env), message) }

# What is to be released: one thing, by a plain name; a private repository asks first, and an answer is held to what was asked.
# The caller of a private repository starts on the owner's answer, and has the job that asks.
ANSWER = { "issue_comment" => { "types" => ["created"] } }.freeze
ASKS = { "owner" => { "uses" => "Get-Sybers/BalrogsGate/.github/workflows/reusable-release-ask.yml@v1.2.3" } }.freeze
calling = lambda do |events, jobs = {}|
  jobs = { "release" => { "uses" => "Get-Sybers/BalrogsGate/.github/workflows/reusable-release-image.yml@v1.2.3" } }.merge(jobs)
  { ".github/workflows/release.yml" => { "name" => "Release", "on" => events, "jobs" => jobs }.to_yaml.sub(/^['"]on['"]:/, "on:") }
end
what = lambda do |env = {}, files = calling.call(ANSWER, ASKS)|
  run_step(script("ready", "What is to be released"), { "EVENT" => "workflow_dispatch", "PRIVATE" => "false", "IMAGE" => "", "TEMPLATE" => "", "LATEST" => "false",
    "CALLER" => "Owner/Repo/.github/workflows/release.yml@refs/heads/main", "COMMENT" => "", "REQUEST" => "" }.merge(env), files: files)
end
said = ->(next_, kind, name, latest = "false") { { "next" => next_, "kind" => kind, "name" => name, "names" => name, "latest" => latest } }
{ { "IMAGE" => "my-tool_2.x" } => said.call("release", "image", "my-tool_2.x"), { "TEMPLATE" => "op-connect", "LATEST" => "true" } => said.call("release", "template", "op-connect", "true"),
  { "IMAGE" => "one", "PRIVATE" => "true" } => said.call("ask", "image", "one"), { "TEMPLATE" => "one", "PRIVATE" => "true" } => said.call("ask", "template", "one") }.each do |env, wanted|
  result = what.call(env)
  fail!("what: #{env}: #{result}") unless result[:ok] && result[:written] == wanted
end
# A private repository whose caller could not ask, or would not hear the answer, would wait for ever.
fail!("what: a public repository needs neither") unless what.call({ "IMAGE" => "one" }, calling.call({ "workflow_dispatch" => nil }))[:ok]
{ "no job that asks" => [ANSWER, {}], "no trigger for the answer" => [{ "workflow_dispatch" => nil }, ASKS], "a trigger of another kind" => [{ "issue_comment" => { "types" => ["edited"] } }, ASKS] }.each do |case_, (events, jobs)|
  refused!("what: a private repository with #{case_}", what.call({ "IMAGE" => "one", "PRIVATE" => "true" }, calling.call(events, jobs)), "and the job that calls reusable-release-ask.yml")
end
{ {} => "Name one thing", { "IMAGE" => "one", "TEMPLATE" => "two" } => "Name one thing", { "IMAGE" => "One" } => "one lower-case name", { "IMAGE" => "a/b" } => "one lower-case name",
  { "TEMPLATE" => "../one" } => "one lower-case name", { "TEMPLATE" => "one\ntwo" } => "one lower-case name" }.each { |env, message| refused!("what: #{env}", what.call(env), message) }
question = ->(asked) { "@Owner, may this be released?\r\n\r\n<!-- balrogsgate release #{JSON.generate(asked)} -->\r\n" }
ASKED = { "image" => "", "template" => "bookmvrk", "latest" => false, "version" => "v0.8.10", "commit" => "abc1234567" }.freeze
answer = ->(comment, asked = ASKED, env = {}) { what.call({ "EVENT" => "issue_comment", "PRIVATE" => "true", "COMMENT" => comment, "REQUEST" => question.call(asked) }.merge(env)) }
["approve", "Approve", " APPROVE \r\n"].each { |comment| fail!("answer: #{comment.inspect}: #{answer.call(comment)}") unless answer.call(comment)[:written] == said.call("release", "template", "bookmvrk") }
fail!("answer: an image with latest") unless answer.call("approve", ASKED.merge("template" => "", "image" => "one", "latest" => true))[:written] == said.call("release", "image", "one", "true")
{ "reject" => "rejected", "I approve of the colour" => "nothing", "approve?" => "nothing", "" => "nothing", "$(id)" => "nothing" }.each do |comment, wanted|
  result = answer.call(comment)
  fail!("answer: #{comment.inspect}: #{result}") unless result[:ok] && result[:written] == { "next" => wanted }
end
refused!("answer: a repeated run", answer.call("approve", ASKED, { "GITHUB_RUN_ATTEMPT" => "2" }), "good for one run")
refused!("answer: another commit", answer.call("approve", ASKED.merge("commit" => "fff")), "has moved on")
refused!("answer: a question that names nothing", answer.call("approve", {}), "does not say what was asked for")
refused!("answer: no question at all", what.call({ "EVENT" => "issue_comment", "PRIVATE" => "true", "COMMENT" => "approve", "REQUEST" => "<!-- balrogsgate release {" }), "does not say what was asked for")
refused!("answer: a name that is none", answer.call("approve", ASKED.merge("template" => "../x")), "one lower-case name")

# A pull request that changes a caller: everything it offers is read from the file, and it can never lead to a release.
offer = lambda do |inputs, env = {}, events = {}, jobs = {}|
  what.call({ "EVENT" => "pull_request", "CALLER" => "Owner/Repo/.github/workflows/release.yml@refs/pull/7/merge" }.merge(env), calling.call({ "workflow_dispatch" => { "inputs" => inputs } }.merge(events), jobs))
end
choice = ->(*options) { { "type" => "choice", "options" => options } }
{ "templates" => [{ "template" => choice.call("op-connect", "semaphore") }, "template", "op-connect semaphore"], "images, and another input" => [{ "image" => choice.call("one"), "latest" => { "type" => "boolean" } }, "image", "one"] }.each do |case_, (inputs, kind, names)|
  [[{}, {}, {}], [{ "PRIVATE" => "true" }, ANSWER, ASKS]].each do |env, events, jobs|
    result = offer.call(inputs, env, events, jobs)
    fail!("offer: #{case_}: #{result}") unless result[:ok] && result[:written] == { "next" => "rehearsal", "kind" => kind, "names" => names }
  end
end
{ "nothing" => [{}, "has to offer"], "both" => [{ "image" => choice.call("one"), "template" => choice.call("two") }, "has to offer"], "no list" => [{ "image" => { "type" => "string" } }, "has to offer"],
  "an input of another name" => [{ "tool" => choice.call("one") }, "has to offer"], "a name that is none" => [{ "template" => choice.call("one", "../two") }, "offers '../two'"],
  "two names in one" => [{ "template" => choice.call("one two") }, "offers 'one two'"] }.each { |case_, (inputs, message)| refused!("offer: #{case_}", offer.call(inputs), message) }
refused!("offer: a private repository whose owner could not answer", offer.call({ "template" => choice.call("one") }, { "PRIVATE" => "true" }, {}, ASKS), "needs the trigger 'issue_comment'")
refused!("offer: a private repository whose owner is not asked", offer.call({ "template" => choice.call("one") }, { "PRIVATE" => "true" }, ANSWER), "the job that calls reusable-release-ask.yml")

# The name and the version, from the Dockerfile or the manifest.
NAME = script("ready", "Name the image and read its version")
ONE = { "group" => { "default" => { "targets" => %w[one] } }, "target" => { "one" => { "context" => ".", "dockerfile" => "one/Dockerfile", "args" => { "REVISION" => "abc" } } } }.freeze
FILES = { "one/Dockerfile" => "ARG V=v1.2.3\nFROM scratch\nARG V\n" }.freeze
name = lambda do |env = {}, printed: ONE, files: FILES|
  run_step(NAME, { "NEXT" => "release", "KIND" => "image", "NAMES" => "one", "BAKE_FILE" => "docker-bake.hcl", "VERSION_ARG" => "V" }.merge(env), tools: { "docker" => "cat <<'JSON'\n#{JSON.generate(printed)}\nJSON" }, files: files)
end
result = name.call
fail!("name: #{result}") unless result[:ok] && result[:written] == { "image" => "ghcr.io/owner/repo/one", "version" => "v1.2.3", "tag" => "one/v1.2.3" }
{ "no argument" => [{ "VERSION_ARG" => "" }, "version-arg has to name"], "a malformed argument" => [{ "VERSION_ARG" => "V$(id)" }, "version-arg has to name"] }.each { |case_, (env, message)| refused!("name: #{case_}", name.call(env), message) }
group = { "group" => { "default" => { "targets" => %w[all] }, "all" => { "targets" => %w[one two] } }, "target" => { "one" => {}, "two" => {} } }
refused!("name: a group", name.call({ "NAMES" => "all" }, printed: group), "one run releases one image")
refused!("name: the default group", name.call({ "NAMES" => "default" }, printed: { "group" => { "default" => { "targets" => %w[one two] } }, "target" => { "one" => {}, "two" => {} } }), "one run releases one image")
{ "no version" => "FROM scratch\n", "a version that is none" => "ARG V=1.2.3\n" }.each { |case_, text| refused!("name: #{case_}", name.call(files: { "one/Dockerfile" => text }), "has to hold its version") }
overridden = JSON.parse(JSON.generate(ONE)).tap { |bake| bake["target"]["one"]["args"]["V"] = "v9.9.9" }
refused!("name: a Bake file that gives the version", name.call(printed: overridden), "a value of its own")
BAKERY = { "playbooks/bake-template.yml" => "- hosts: localhost\n", "galaxy.yml" => "namespace: get_sybers\nname: lxc\nlicense:\n  - AGPL-3.0-only\n" }.freeze
template = ->(manifest, files = BAKERY) { name.call({ "KIND" => "template", "NAMES" => "op-connect", "VERSION_ARG" => "" }, files: files.merge("templates/op-connect/template.yml" => manifest)) }
["lxc_template_version: \"0.1.3\"\n", "lxc_template_version: 0.1.3 # raised\n"].each do |manifest|
  result = template.call("---\nlxc_template_name: op-connect\nlxc_template_service_version: \"9.9.9\"\n#{manifest}")
  fail!("name: a template: #{result}") unless result[:ok] && result[:written] == { "image" => "ghcr.io/owner/repo/op-connect", "version" => "v0.1.3", "tag" => "op-connect/v0.1.3" } && result[:calls].empty?
end
["lxc_template_version: \"0.1\"\n", "lxc_template_version: \"{{ x }}\"\n", "lxc_template_name: x\n", "lxc_template_version: \"0.1.3\"\nlxc_template_version: \"0.1.4\"\n"].each { |manifest| refused!("name: the manifest #{manifest.inspect}", template.call(manifest), "has to hold its version") }
refused!("name: a template that is not there", name.call({ "KIND" => "template", "NAMES" => "other" }, files: BAKERY), "A template needs its manifest")
refused!("name: a repository without a bake play", template.call("lxc_template_version: \"0.1.3\"\n", {}), "A template needs its manifest")

# In a pull request each name is read, none is handed on, and nothing the repository has may be missing from the list.
two = %w[a b].to_h { |item| ["templates/#{item}/template.yml", "lxc_template_version: \"0.1.3\"\n"] }
rehearse = ->(names, files, env = {}) { name.call({ "NEXT" => "rehearsal", "KIND" => "template", "NAMES" => names, "VERSION_ARG" => "" }.merge(env), files: BAKERY.merge(files)) }
result = rehearse.call("a b", two)
fail!("rehearsal: templates: #{result}") unless result[:ok] && result[:written].empty? && %w[a b].all? { |item| result[:out].include?("ghcr.io/owner/repo/#{item}:v0.1.3") }
refused!("rehearsal: a template the list has not", rehearse.call("a", two), "does not offer the template b")
refused!("rehearsal: a template that is not there", rehearse.call("a b c", two), "templates/c/template.yml")
refused!("rehearsal: the second without a version", rehearse.call("a b", two.merge("templates/b/template.yml" => "lxc_template_name: b\n")), "The manifest of b has to hold its version")
images = { "group" => { "default" => { "targets" => %w[one two] } }, "target" => %w[one two].to_h { |item| [item, { "dockerfile" => "one/Dockerfile" }] } }
result = name.call({ "NEXT" => "rehearsal", "NAMES" => "one two" }, printed: images)
fail!("rehearsal: images: #{result}") unless result[:ok] && result[:written].empty? && result[:calls].size == 3
refused!("rehearsal: an image the list has not", name.call({ "NEXT" => "rehearsal", "NAMES" => "one" }, printed: images), "does not offer the image two")

# Nobody but the owner can approve: what GitHub would ask, before it is asked.
RULE = { "type" => "required_reviewers", "prevent_self_review" => false, "reviewers" => [{ "type" => "User", "reviewer" => { "login" => "Owner" } }] }.freeze
RIGHT = { "can_admins_bypass" => false, "protection_rules" => [RULE, { "type" => "branch_policy" }] }.freeze
BRANCH = { "branch_policies" => [{ "name" => "main", "type" => "branch" }] }.freeze
gate = lambda do |environment, policies = BRANCH|
  # As gh does it: --jq filters the answer.
  gh = <<~BASH
    case "$2" in
      */deployment-branch-policies) jq -r "$4" <<'JSON'
    #{JSON.generate(policies)}
    JSON
      ;;
      *) #{environment ? "cat <<'JSON'\n#{JSON.generate(environment)}\nJSON\n" : 'echo "gh: Not Found (HTTP 404)" >&2; exit 1'}
      ;;
    esac
  BASH
  run_step(script("ready", settings), { "DEFAULT_BRANCH" => "main" }, tools: { "gh" => gh })
end
result = gate.call(RIGHT)
fail!("gate: the right settings were refused: #{result}") unless result[:ok] && result[:calls].first == "api repos/Owner/Repo/environments/release"
user = ->(login, type = "User") { { "type" => type, "reviewer" => type == "User" ? { "login" => login } : { "slug" => login } } }
{ "no environment" => [nil, BRANCH, "has no environment 'release'"], "no reviewer" => [RIGHT.merge("protection_rules" => [{ "type" => "branch_policy" }]), BRANCH, "it has: nobody"],
  "somebody else" => [RIGHT.merge("protection_rules" => [RULE.merge("reviewers" => [user.call("Else")])]), BRANCH, "it has: User Else"],
  "somebody beside the owner" => [RIGHT.merge("protection_rules" => [RULE.merge("reviewers" => [user.call("Owner"), user.call("Else")])]), BRANCH, "it has: User Owner, User Else"],
  "a team of that name" => [RIGHT.merge("protection_rules" => [RULE.merge("reviewers" => [user.call("Owner", "Team")])]), BRANCH, "it has: Team Owner"],
  "administrators who may skip" => [RIGHT.merge("can_admins_bypass" => true), BRANCH, "administrators may skip"], "a setting that is not told" => [RIGHT.except("can_admins_bypass"), BRANCH, "administrators may skip"],
  "an owner who may not answer" => [RIGHT.merge("protection_rules" => [RULE.merge("prevent_self_review" => true)]), BRANCH, "'Prevent self-review' is on"],
  "every branch" => [RIGHT, { "branch_policies" => [] }, "allowed are: all"], "another branch too" => [RIGHT, { "branch_policies" => [{ "name" => "main", "type" => "branch" }, { "name" => "*", "type" => "branch" }] }, "allowed are: branch main, branch *"],
  "a tag of that name" => [RIGHT, { "branch_policies" => [{ "name" => "main", "type" => "tag" }] }, "allowed are: tag main"] }.each { |case_, (environment, policies, message)| refused!("gate: #{case_}", gate.call(environment, policies), message) }

# The owner's yes to this very run.
YES = script("publish", "The owner said yes to this run")
yes = ->(approvals, env = {}) { run_step(YES, { "EVENT" => "workflow_dispatch", "PRIVATE" => "false", "ANSWERED_BY" => "" }.merge(env), tools: { "gh" => "cat <<'JSON'\n#{JSON.generate(approvals)}\nJSON" }) }
review = ->(state, login, environment = "release") { { "state" => state, "user" => { "login" => login }, "environments" => [{ "name" => environment }] } }
result = yes.call([review.call("approved", "Owner")])
fail!("yes: #{result}") unless result[:ok] && result[:calls] == ["api repos/Owner/Repo/actions/runs/7/approvals"]
fail!("yes: an owner who first said no and then yes") unless yes.call([review.call("rejected", "Owner"), review.call("approved", "Owner")], { "GITHUB_RUN_ATTEMPT" => "2" })[:ok]
{ "nobody" => [], "somebody else" => [review.call("approved", "Else")], "the owner and somebody else" => [review.call("approved", "Owner"), review.call("approved", "Else")], "a no" => [review.call("rejected", "Owner")],
  "a yes to another environment" => [review.call("approved", "Owner", "staging")] }.each { |case_, approvals| refused!("yes: #{case_}", yes.call(approvals), "has not approved this run") }
PRIVATE = { "EVENT" => "issue_comment", "PRIVATE" => "true", "ANSWERED_BY" => "Owner" }.freeze
result = yes.call([], PRIVATE)
fail!("yes: the owner's comment: #{result}") unless result[:ok] && result[:calls].empty?
[{ "ANSWERED_BY" => "Else" }, { "ANSWERED_BY" => "" }, { "EVENT" => "workflow_dispatch" }, { "GITHUB_RUN_ATTEMPT" => "2" }].each { |env| refused!("yes: in private, #{env}", yes.call([review.call("approved", "Owner")], PRIVATE.merge(env)), "has not approved this run") }

# Published already, not published, and no clear answer; and the same for the Git tag.
asked = script("ready", "Refuse a version that is published already")
fail!("the two questions whether a version is published must be the same") unless script("publish", "Publish the scanned digest under its version").include?(asked.rstrip)
IMAGE = { "IMAGE" => "ghcr.io/owner/repo/one", "VERSION" => "v1.2.3" }.freeze
MISSING = 'echo "ERROR: ghcr.io/owner/repo/one:v1.2.3: not found" >&2; exit 1'
refuse = ->(reply) { run_step(asked, IMAGE, tools: { "docker" => reply }) }
fail!("a version that is not there was refused") unless refuse.call(MISSING)[:ok]
refused!("a published version", refuse.call("echo there"), "is published already")
["echo 'ERROR: failed to authorize: 403 Forbidden' >&2; exit 1", "echo 'ERROR: dial tcp: lookup ghcr.io: no such host' >&2; exit 1", "exit 1"].each { |reply| refused!("an unclear answer: #{reply}", refuse.call(reply), "Cannot tell whether") }
tagged = ->(reply) { run_step(script("ready", "Refuse a version whose Git tag is on another commit"), { "TAG" => "one/v1.2.3" }, tools: { "gh" => reply }) }
NOT_FOUND = 'echo "gh: Not Found (HTTP 404)" >&2; exit 1'
[NOT_FOUND, %q(echo '{"object":{"sha":"abc1234567"}}')].each { |reply| fail!("tag: #{reply} was refused: #{tagged.call(reply)}") unless tagged.call(reply)[:ok] }
refused!("tag: another commit", tagged.call(%q(echo '{"object":{"sha":"fff"}}')), "is on another commit")
refused!("tag: no clear answer", tagged.call('echo "gh: Server Error (HTTP 502)" >&2; exit 1'), "Cannot tell whether the Git tag")

# The question a private repository asks: to the owner, about one commit, and one at a time.
ask = lambda do |env = {}, open: [], tags: []|
  gh = <<~BASH
    case "$1 $2" in
      "issue list") cat <<'JSON'
    #{JSON.generate(open)}
    JSON
      ;;
      "issue create") echo "https://github.com/Owner/Repo/issues/9" ;;
      api*) printf '%s\\n' #{tags.join(' ')} ;;
    esac
  BASH
  run_step(script("ask", "Open the issue the owner answers in"), { "KIND" => "template", "NAME" => "bookmvrk", "LATEST" => "false", "IMAGE" => "ghcr.io/owner/repo/bookmvrk", "VERSION" => "v0.8.10" }.merge(env), tools: { "gh" => gh })
end
marked = ->(title, number) { { "number" => number, "title" => title, "body" => question.call(ASKED) } }
result = ask.call(open: [marked.call("Release bookmvrk v0.8.9", 3), marked.call("Release bookmvrk-extra v1.0.0", 4), { "number" => 5, "title" => "Release bookmvrk v0.8.8", "body" => "written by hand" }], tags: %w[bookmvrk/v0.8.7 bookmvrk/v0.8.10-x bookmvrk/v0.8.9])
fail!("ask: #{result}") unless result[:ok] && result[:out].include?("Asked in https://github.com/Owner/Repo/issues/9. This run releases nothing.")
fail!("ask: an older question about the same image is closed, and no other: #{result[:calls]}") unless result[:calls].grep(/\Aissue close/).map { |call| call[/close (\d+)/, 1] } == ["3"]
fail!("ask: the owner must be asked by name: #{result[:calls]}") unless result[:calls].grep(/\Aissue create/).first.include?("--title Release bookmvrk v0.8.10 --assignee Owner")
text = result[:left].fetch("question.md")
["@Owner, may this be released?", "| Template | `bookmvrk` |", "| Version | `v0.8.10` |", "commit/abc1234567", "| Goes to | `ghcr.io/owner/repo/bookmvrk:v0.8.10` |", "- `approve`", "- `reject`"].each { |line| fail!("ask: the question lacks #{line}: #{text}") unless text.include?(line) }
# What was asked is what an answer releases.
result = what.call({ "EVENT" => "issue_comment", "PRIVATE" => "true", "COMMENT" => "approve", "REQUEST" => text })
fail!("ask and answer do not fit: #{result}") unless result[:ok] && result[:written] == said.call("release", "template", "bookmvrk")
result = what.call({ "EVENT" => "issue_comment", "PRIVATE" => "true", "COMMENT" => "approve", "REQUEST" => ask.call({ "KIND" => "image", "NAME" => "one", "LATEST" => "true" })[:left].fetch("question.md") })
fail!("ask and answer do not fit for an image: #{result}") unless result[:ok] && result[:written] == said.call("release", "image", "one", "true")

# What the owner hears back.
back = ->(env) { run_step(script("answer", "Answer in the issue"), { "ISSUE" => "9", "NEXT" => "release", "PUBLISHED" => "skipped", "DIGEST" => "sha256:x" }.merge(IMAGE).merge(env), tools: { "gh" => "" })[:calls] }
{ { "PUBLISHED" => "success" } => /\Aissue close 9 --reason completed --comment Released `ghcr.io\/owner\/repo\/one:v1.2.3`/, { "NEXT" => "rejected" } => /\Aissue close 9 --reason not planned/,
  { "PUBLISHED" => "failure" } => /\Aissue comment 9 --body Nothing was released/, { "NEXT" => "" } => /\Aissue comment 9 --body Nothing was released/ }.each { |env, wanted| fail!("back: #{env}: #{back.call(env)}") unless back.call(env).size == 1 && back.call(env).first.match?(wanted) }
# The caller starts it whatever became of the release, so that is what it looks at. A comment that was no answer leaves `next` at
# `nothing`, and one of somebody else leaves the whole release skipped.
fail!("the owner hears back whatever happened, and nothing after a comment that was no answer: #{ALL.dig('answer', 'if')}") unless ALL.dig("answer", "if").split.join(" ") ==
  "github.event_name == 'issue_comment' && (#{GIVEN}.result == 'failure' || contains(fromJSON('[\"release\", \"rejected\"]'), #{GIVEN}.outputs.next))"

# The build of an image: into a folder and no registry, for the platforms asked for, with provenance and an SBOM.
build = script("build", "Build the image from the caller's Bake target")
fail!("the image must be built into the one folder Bake may write to, for the platforms asked for, with provenance and an SBOM") unless
  ["$BAKE_TARGET.platform=$platform", "$BAKE_TARGET.output=type=oci,tar=false,dest=$release/layout", '--allow "fs.write=$release"', "--provenance=mode=max", '--sbom="generator=$SBOM"'].all? { |part| build.include?(part) }
steps("build").each { |item| fail!("build: #{item['name']} puts something into a registry") if item["run"].to_s.match?(/--push|type=registry|imagetools create|oras |docker push/) }
shared = steps("build").map { |item| item["name"] }.last(2)
fail!("build: what is handed on belongs to both kinds: #{shared}") unless shared == ["Put it into one file, and say what it is", "Keep it for the job that publishes"]
steps("build").each_with_index do |item, place|
  next if place < index("build", "Set up QEMU") || shared.include?(item["name"])
  kind = place < index("build", "Set up Python") ? "image" : "template"
  fail!("build: #{item['name']} belongs to #{kind} and must say so") unless item["if"].to_s.start_with?("needs.ready.outputs.kind == '#{kind}'")
end

# What was built: every platform asked for is scanned by its digest, and none beyond them is there.
SCAN = script("build", "Vulnerability gate for each platform digest")
manifest = {
  "manifests" => [
    { "digest" => "sha256:amd64", "platform" => { "os" => "linux", "architecture" => "amd64" } },
    { "digest" => "sha256:arm64", "platform" => { "os" => "linux", "architecture" => "arm64", "variant" => "v8" } },
    { "digest" => "sha256:attestation", "platform" => { "os" => "unknown", "architecture" => "unknown" } }
  ]
}
LAYOUT = "../release/layout".freeze
scan = lambda do |built|
  run_step(SCAN, { "PLATFORMS" => "linux/amd64,linux/arm64", "DIGEST" => "sha256:index" }, tools: { "trivy" => "" },
           files: { "#{LAYOUT}/blobs/sha256/index" => JSON.generate(built), "#{LAYOUT}/oci-layout" => "{}", "#{LAYOUT}/index.json" => "{}" })
end
result = scan.call(manifest)
scanned = result[:calls].grep(/\Aimage /).map { |call| call.split.last }
fail!("each platform must be scanned by its digest: #{result}") unless result[:ok] && scanned == ["TEMP/platforms@sha256:amd64", "TEMP/platforms@sha256:arm64"]
fail!("the scanner must find the platforms at the top of its list: #{result[:left].keys}") unless JSON.parse(result[:left].fetch("platforms/index.json"))["manifests"] == manifest["manifests"]
result = scan.call({ "manifests" => manifest["manifests"] + [{ "digest" => "sha256:armv7", "platform" => { "os" => "linux", "architecture" => "arm", "variant" => "v7" } }] })
fail!("a runnable platform nobody asked to scan passed: #{result}") if result[:ok] || !result[:out].include?("beyond the requested set") || result[:calls].any? { |call| call.start_with?("image ") }

# A template: one sealed file of the version that was asked about becomes the one layer of an image.
SEALED = "not really a root filesystem".freeze
FILE = "debian-13-op-connect_0.1.3_amd64.tar.zst".freeze
make = lambda do |files = {}, env = {}|
  sealed = { "build/op-connect/#{FILE}" => SEALED, "build/op-connect/#{FILE}.sha256" => "#{Digest::SHA256.hexdigest(SEALED)}  #{FILE}\n", "galaxy.yml" => BAKERY["galaxy.yml"] }
  run_step(script("build", "Make an image of the sealed template"), { "NAME" => "op-connect", "VERSION" => "v0.1.3" }.merge(env), files: sealed.merge(files).compact, tools: { "zstd" => 'cat "${@: -1}"' })
end
result = make.call
fail!("template: #{result}") unless result[:ok]
config, made = %w[config.json manifest.json].map { |file| JSON.parse(result[:left].fetch(file)) }
sha = "sha256:#{Digest::SHA256.hexdigest(SEALED)}"
# In the folder each file stands under its own digest, and the list names the one image.
parts = [SEALED, result[:left].fetch("config.json"), result[:left].fetch("manifest.json")].to_h { |part| ["release/layout/blobs/sha256/#{Digest::SHA256.hexdigest(part)}", part] }
fail!("template: the folder: #{result[:left].keys}") unless result[:left].select { |path, _| path.include?("/blobs/") } == parts && result[:left].fetch("release/layout/oci-layout") == %({"imageLayoutVersion":"1.0.0"}\n)
digest = "sha256:#{Digest::SHA256.hexdigest(result[:left].fetch('manifest.json'))}"
fail!("template: the list: #{result}") unless result[:written] == { "digest" => digest } && JSON.parse(result[:left].fetch("release/layout/index.json"))["manifests"] ==
  [{ "mediaType" => "application/vnd.oci.image.manifest.v1+json", "digest" => digest, "size" => result[:left].fetch("manifest.json").bytesize }]
fail!("template: the manifest: #{made}") unless made["layers"] == [{ "mediaType" => "application/vnd.oci.image.layer.v1.tar+zstd", "digest" => sha, "size" => SEALED.bytesize }] &&
  made.dig("config", "digest") == "sha256:#{Digest::SHA256.hexdigest(result[:left].fetch('config.json'))}" && made.dig("config", "size") == result[:left].fetch("config.json").bytesize
labels = config.dig("config", "Labels")
fail!("template: the config: #{config}") unless config["architecture"] == "amd64" && config.dig("rootfs", "diff_ids") == [sha] && config.dig("config", "StopSignal") == "SIGRTMIN+3" &&
  labels["org.opencontainers.image.version"] == "0.1.3" && labels["org.opencontainers.image.licenses"] == "AGPL-3.0-only" && labels["org.opencontainers.image.revision"] == "abc1234567" &&
  labels["org.opencontainers.image.description"] == "get_sybers.lxc hardened LXC template: op-connect" && labels["org.opencontainers.image.source"] == "https://github.com/Owner/Repo"
refused!("template: another version than the one asked about", make.call({}, { "VERSION" => "v0.1.4" }), "The bake has to leave one file")
refused!("template: two sealed files", make.call({ "build/op-connect/other_0.1.3_amd64.tar.zst" => "x" }), "The bake has to leave one file")
result = make.call({ "build/op-connect/#{FILE}" => "changed since it was sealed" })
fail!("template: a file that is not the sealed one was taken") if result[:ok] || !result[:written].empty? || result[:left].keys.any? { |path| path.include?("/blobs/") }
# What an image is built with comes by its digest: the builder, the emulator of other machines and what lists the packages.
read = step("ready", "Read that list")
Dir.mktmpdir("tools-") do |dir|
  FileUtils.mkdir_p(File.join(dir, "build/gate/.github"))
  FileUtils.cp_r(File.join(ROOT, ".github/release-images"), File.join(dir, "build/gate/.github"))
  _, status = Open3.capture2e({ "GITHUB_OUTPUT" => File.join(dir, "output") }, "bash", "-eo", "pipefail", "-c", read["run"], chdir: dir)
  tools = File.readlines(File.join(dir, "output"), chomp: true).to_h { |line| line.split("=", 2) }
  fail!("the images that build: #{tools}") unless status.success? && tools.keys == %w[buildkit binfmt sbom] && tools.values.all? { |image| image.match?(/\A[\w.\/-]+:[\w.-]+@sha256:\h{64}\z/) }
  fail!("the images do not reach the job that builds") unless tools.keys.all? { |name| JOBS.dig("ready", "outputs", name) == "${{ steps.tools.outputs.#{name} }}" }
end
fail!("a builder from elsewhere") unless step("build", "Set up QEMU")["with"] == { "image" => "${{ needs.ready.outputs.binfmt }}", "cache-image" => false } &&
  step("build", "Set up Buildx")["with"] == { "driver-opts" => "image=${{ needs.ready.outputs.buildkit }}" } && step("build", "Build the image from the caller's Bake target").dig("env", "SBOM") == "${{ needs.ready.outputs.sbom }}"
bake = script("build", "Install what bakes a template")
fail!("template: nothing is carried over from an earlier bake") if steps("build").any? { |item| item["uses"].to_s.include?("actions/cache") } || !bake.include?("ansible-galaxy collection install --offline -r")
# What bakes it comes from this very workflow's repository, each package with its checksum, and nothing beside the list.
listed = step("build", "Checkout the list of what bakes a template")
fail!("template: the list of what bakes it: #{listed}") unless listed["if"] == "needs.ready.outputs.kind == 'template'" && listed["with"] == {
  "repository" => "${{ job.workflow_repository }}", "ref" => "${{ job.workflow_sha }}", "path" => "build/gate", "persist-credentials" => false, "sparse-checkout" => ".github/bake-template"
}
fail!("template: a package comes without its checksum") unless bake.scan(/pip" install[^\n]*|pip install[^\n]*/) == ["pip install --quiet --require-hashes -r build/gate/.github/bake-template/requirements.txt"]
packages = ->(count) { (1..count).map { |number| { "Name" => "p#{number}" } } }
hole = ->(severity, fixed) { { "VulnerabilityID" => "CVE-1", "PkgName" => "p1", "InstalledVersion" => "1", "Severity" => severity }.merge(fixed ? { "FixedVersion" => fixed } : {}) }
checked = lambda do |count, holes, programs = []|
  scan = JSON.generate({ "Results" => [{ "Class" => "os-pkgs", "Target" => "debian", "Packages" => packages.call(count), "Vulnerabilities" => holes }, { "Class" => "lang-pkgs", "Target" => "usr/bin/tool", "Vulnerabilities" => programs }] })
  # The summary goes to the output, to be read here.
  run_step(script("build", "Vulnerability gate for the template"), { "DIGEST" => "sha256:x", "GITHUB_STEP_SUMMARY" => "/dev/stdout" }, tools: { "trivy" => "case \"$1\" in image) cat > scan.json <<'JSON'\n#{scan}\nJSON\n;; esac" })
end
result = checked.call(180, [hole.call("CRITICAL", nil), hole.call("HIGH", ""), hole.call("MEDIUM", "2")])
fail!("template: holes nobody has fixed must not stop it: #{result}") unless result[:ok] && result[:calls].first.end_with?(" --input TEMP/release/layout@sha256:x") && result[:calls].last == "convert --format spdx-json --output release/contents.spdx.json scan.json"
%w[CRITICAL HIGH].each { |severity| refused!("template: a #{severity} hole with a fix", checked.call(180, [hole.call(severity, "2")]), "#{severity} CVE-1: p1 1, fixed in 2 (debian)") }
refused!("template: a scan that found next to nothing", checked.call(3, []), "did not find the packages")
result = checked.call(180, [], [hole.call("HIGH", "2"), hole.call("LOW", "2")])
fail!("template: a hole in a pinned program is told and stops nothing: #{result}") unless result[:ok] && result[:out].include?("- HIGH CVE-1: p1 1, fixed in 2 (usr/bin/tool)") && !result[:out].include?("LOW")
fail!("template: nothing is told where there is nothing") if checked.call(180, [])[:out].include?("Known holes")

# What one job hands to the other: one file, named after its image, for as long as the owner may take to answer.
kept, taken = step("build", "Keep it for the job that publishes")["with"], step("publish", "Take the scanned image")["with"]
fail!("the file must be handed on as it is: #{kept}") unless kept["archive"] == false && kept["if-no-files-found"] == "error" && kept["name"] == "${{ format('release-{0}.tar', needs.ready.outputs.name) }}" &&
  kept["path"] == "${{ runner.temp }}/${{ format('release-{0}.tar', needs.ready.outputs.name) }}" && taken == { "name" => kept["name"], "path" => "${{ runner.temp }}" }
[["build", "Put it into one file, and say what it is"], ["publish", "It is the one that was scanned"]].each { |job, name| fail!("#{name}: another file") unless step(job, name).dig("env", "FILE") == kept["name"] }
fail!("a private repository has its answer already and pays for what is kept: #{kept['retention-days']}") unless kept["retention-days"] == "${{ github.event.repository.private && 1 || 7 }}"

# Publishing takes nothing on trust that the repository's own code has made: it is the scanned image, and nothing in it leads elsewhere.
BUILT = '{"manifests":[]}'.freeze
SCANNED = "sha256:#{Digest::SHA256.hexdigest(BUILT)}".freeze
sealed = lambda do |spoil = nil, digest: SCANNED|
  Dir.mktmpdir("release-tar-") do |dir|
    blobs = File.join(dir, "layout/blobs/sha256")
    FileUtils.mkdir_p(blobs)
    File.write(File.join(blobs, Digest::SHA256.hexdigest(BUILT)), BUILT)
    spoil&.call(dir, File.join(blobs, Digest::SHA256.hexdigest(BUILT)))
    whole = Dir.mktmpdir("release-whole-") do |to|
      system("tar", "-C", dir, "-cf", File.join(to, "one.tar"), ".", exception: true)
      File.binread(File.join(to, "one.tar"))
    end
    run_step(script("publish", "It is the one that was scanned"), { "DIGEST" => digest, "FILE" => "release-one.tar" }, files: { "../release-one.tar" => whole })
  end
end
result = sealed.call
fail!("publish: the scanned image was refused: #{result}") unless result[:ok] && result[:left].keys == ["release/layout/blobs/sha256/#{Digest::SHA256.hexdigest(BUILT)}"]
["", "latest", "sha256:abc", "#{SCANNED}\nsha256:x"].each { |digest| refused!("publish: the digest #{digest.inspect}", sealed.call(digest: digest), "no scanned digest") }
refused!("publish: another image than the scanned one", sealed.call(->(_, blob) { File.write(blob, "another") }), "not the image that was scanned")
refused!("publish: an image that is not there", sealed.call(->(_, blob) { File.delete(blob) }), "not the image that was scanned")
{ "a link to a file" => ->(dir, _) { File.symlink("/etc/passwd", File.join(dir, "contents.spdx.json")) }, "a link in place of a folder" => ->(dir, _) { File.symlink("/tmp", File.join(dir, "layout/ingest")) },
  "a second name for a file" => ->(dir, blob) { File.link(blob, File.join(dir, "again")) }, "a pipe" => ->(dir, _) { File.mkfifo(File.join(dir, "pipe")) } }.each do |what_, spoil|
  result = sealed.call(spoil)
  refused!("publish: #{what_}", result, "may hold files and folders, and nothing else")
  fail!("publish: #{what_}: it was unpacked before it was looked at") unless result[:left].empty?
end
# Whatever can fail without having written anything comes before the first write.
writes = index("publish", "Publish the scanned digest under its version")
fail!("publish: something is fetched or looked at after the first write") unless steps("publish")[writes..].none? { |item| item["run"].to_s.include?("curl ") || item["uses"].to_s.match?(/installer|download-artifact/) } &&
  steps("publish").first(writes).none? { |item| item["run"].to_s.match?(/imagetools create|oras attach|cosign sign|--method POST/) }
listed = step("publish", "Put the list of what is in the template beside it")
fail!("publish: the list of what is in a template: #{listed}") unless listed["if"] == "needs.ready.outputs.kind == 'template'" && listed["working-directory"] == "${{ runner.temp }}/release" &&
  listed["run"] == 'oras attach --artifact-type application/spdx+json "$IMAGE@$DIGEST" contents.spdx.json:application/spdx+json'

# The digest under its version, and under latest only where that was asked for.
promote = lambda do |env = {}, digest: "sha256:scanned", there: false|
  docker = <<~BASH
    case "$*" in
      "buildx imagetools inspect ghcr.io/owner/repo/one:v1.2.3") #{there ? 'exit 0' : MISSING} ;;
      *--format*) echo "#{digest}" ;;
    esac
  BASH
  run_step(script("publish", "Publish the scanned digest under its version"), IMAGE.merge("DIGEST" => "sha256:scanned", "LATEST" => "false").merge(env), tools: { "docker" => docker })
end
created = ->(reply) { reply[:calls].grep(/imagetools create/).map { |call| call[/--tag (\S+)/, 1] } }
result = promote.call
fail!("promote: #{result}") unless result[:ok] && created.call(result) == ["ghcr.io/owner/repo/one:v1.2.3"] && result[:calls].grep(/create/).all? { |call| call.include?(" --prefer-index=false ") && call.end_with?(" oci-layout://TEMP/release/layout@sha256:scanned") }
result = promote.call({ "LATEST" => "true" })
fail!("promote: latest: #{result}") unless result[:ok] && created.call(result) == ["ghcr.io/owner/repo/one:v1.2.3", "ghcr.io/owner/repo/one:latest"]
result = promote.call(there: true)
fail!("promote: a version published meanwhile was overwritten") if result[:ok] || !created.call(result).empty?
fail!("promote: another digest than the scanned one passed") if promote.call(digest: "sha256:another")[:ok]
%w[Install\ cosign Sign\ the\ image\ (keyless) Attest\ build\ provenance].each { |item| fail!("#{item}: never for a private repository, whose name it would make public") unless step("publish", item)["if"] == "${{ !github.event.repository.private }}" }
tag = ->(reply) { run_step(script("publish", "Tag the commit"), { "TAG" => "one/v1.2.3" }, tools: { "gh" => reply })[:calls].grep(/POST/) }
fail!("tag: #{tag.call(NOT_FOUND)}") unless tag.call('case "$*" in *POST*) ;; *) exit 1 ;; esac') == ["api --method POST repos/Owner/Repo/git/refs -f ref=refs/tags/one/v1.2.3 -f sha=abc1234567"]
fail!("tag: one that is there is left alone") unless tag.call("echo there").empty?

# The two callers to copy: started by hand, in private by the owner's answer, and checked on a pull request that changes them; only the private one asks in an issue.
CHANGED = { "paths" => [".github/workflows/release.yml"] }.freeze
OWNER = { "needs" => ["release"], "if" => "${{ !cancelled() }}", "uses" => "Get-Sybers/BalrogsGate/.github/workflows/reusable-release-ask.yml@REPLACE_WITH_BALROGSGATE_VERSION",
          "permissions" => { "contents" => "read", "issues" => "write" }, "with" => { "release" => "${{ toJSON(needs.release) }}" } }.freeze
{ "release-image.yml" => ["image", { "workflow_dispatch" => nil, "pull_request" => CHANGED }], "release-template.yml" => ["template", { "workflow_dispatch" => nil, "pull_request" => CHANGED }.merge(ANSWER)] }.each do |file, (kind, events)|
  caller_ = YAML.safe_load_file(File.join(ROOT, "templates", file))
  on = caller_["on"] || caller_[true]
  fail!("#{file}: it may start on nothing else than #{events.keys}") unless on.keys == events.keys && %w[issue_comment pull_request].all? { |event| on[event] == events[event] }
  fail!("#{file}: what is released is chosen from a list") unless on.dig("workflow_dispatch", "inputs", kind, "type") == "choice" && on.dig("workflow_dispatch", "inputs").keys == [kind]
  call = caller_.dig("jobs", "release")
  fail!("#{file}: one job, and in a private repository the one that asks behind it") unless caller_["jobs"].except("release") == (events.key?("issue_comment") ? { "owner" => OWNER } : {})
  fail!("#{file}: a run must be named after what it releases, or the owner cannot tell the requests apart") unless caller_["run-name"].to_s.start_with?("${{ inputs.#{kind} && format('Release {0}', inputs.#{kind}) || ")
  fail!("#{file}: the call must hand on what was chosen") unless call.dig("with", kind) == "${{ inputs.#{kind} }}"
  fail!("#{file}: the job that releases writes no issue") if call["permissions"].key?("issues")
  fail!("#{file}: a release may not be cut off halfway") unless caller_.dig("concurrency", "cancel-in-progress") == false
end

puts "release image: ok"
