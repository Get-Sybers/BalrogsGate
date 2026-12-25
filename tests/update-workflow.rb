# The weekly pin raise (.github/workflows/reusable-update.yml): the job that runs
# the updaters never holds the token, the job that holds it runs nothing but gh
# and jq on a raise it has checked, and the commit it publishes is a signed one.
require "base64"
require "fileutils"
require "json"
require "open3"
require "tmpdir"
require "yaml"

ROOT = File.expand_path("..", __dir__)
TEXT = File.read(File.join(ROOT, ".github/workflows/reusable-update.yml"))
WORKFLOW = YAML.safe_load(TEXT)
CALL = (WORKFLOW["on"] || WORKFLOW[true]).fetch("workflow_call")
FIND = WORKFLOW.dig("jobs", "find")
OPEN = WORKFLOW.dig("jobs", "open")
TOKEN = "${{ secrets.UPDATE_PINS_TOKEN }}"

def fail!(message) = raise(message)
def step(job, name) = job.fetch("steps").find { |item| item["name"] == name } || fail!("missing step: #{name}")

# Interface: one secret, passed by name, and no trace of the bot App this workflow used to need.
fail!("the workflow must take the token and nothing else") unless CALL.fetch("secrets").keys == ["UPDATE_PINS_TOKEN"]
fail!("a caller that does not pass the token must fail to start") unless CALL.dig("secrets", "UPDATE_PINS_TOKEN", "required") == true
fail!("the bot App is gone: no App token is minted") if TEXT.include?("create-github-app-token") || TEXT.include?("BOT_APP")
fail!("no job may hold a permission by default") unless WORKFLOW["permissions"] == { "contents" => "none" }
{ "command" => "", "files" => "", "branch" => "automation/update-pins", "environment" => "update-pins" }.each do |name, default|
  fail!("input #{name} must be a string defaulting to #{default.inspect}") unless CALL.dig("inputs", name).slice("type", "default") == { "type" => "string", "default" => default }
end

# find: installs and runs outside code, so nothing in it may reach the token.
fail!("find must only read contents") unless FIND["permissions"] == { "contents" => "read" }
fail!("find must not use an environment") if FIND.key?("environment")
fail!("find must not be handed a secret") if JSON.generate(FIND).include?("secrets.") || JSON.generate(FIND).include?("GH_TOKEN")
fail!("find must not persist credentials") unless FIND["steps"].first.dig("with", "persist-credentials") == false
fail!("find must take a hook release once it is seven days old") unless step(FIND, "Raise pre-commit hook revisions")["run"].include?("--cooldown-days 7")
PARTS = (1..4).map { |n| "changes-#{n}" }.freeze
fail!("find must hand over its answer and the files") unless
  FIND["outputs"] == (["raise"] + PARTS).to_h { |name| [name, "${{ steps.raise.outputs.#{name} }}"] }
own = FIND["steps"].select { |item| JSON.generate(item).include?("github.token") }
fail!("the job's own token is for the caller's command alone: #{own.map { |item| item['name'] }}") unless
  own.map { |item| [item["name"], item["env"]] } == [["Raise repository pins", { "COMMAND" => "${{ inputs.command }}", "GITHUB_TOKEN" => "${{ github.token }}" }]]

# open: holds the token, so it has no checkout, runs no action and no tool that is not the runner's own.
fail!("open must wait for find") unless OPEN["needs"] == ["find"]
fail!("open must not run on a pull request, and must run unless find said there is nothing") unless
  OPEN["if"] == "github.event_name != 'pull_request' && needs.find.outputs.raise != 'false'"
fail!("open must take the token from the environment the caller names") unless OPEN["environment"] == "${{ inputs.environment }}"
fail!("open must hold no permission of its own") unless OPEN["permissions"] == { "contents" => "none" }
fail!("one open at a time") unless OPEN["concurrency"] == { "group" => "update-pins-${{ github.repository }}", "cancel-in-progress" => false }
fail!("open must run no action and have no checkout") if OPEN["steps"].any? { |item| item.key?("uses") }
fail!("the token must not be in the whole job's environment") if OPEN["env"].value?(TOKEN)
OPEN["steps"].each do |item|
  # Text in single quotes is a jq program or words for a message, never a command.
  outside = item["run"].gsub(/'[^']*'/m, "''").scan(%r{(?<![\w./-])(git|pip3?|python3?|curl|wget|npm|prek|make|eval|source|sudo|ssh|bash|sh)(?![\w./-])}).flatten.uniq
  fail!("open: #{item['name']} runs #{outside}, which is not gh, jq or a shell builtin") unless outside.empty?
  fail!("open: #{item['name']} must read its inputs from the environment") if item["run"].include?("${{")
end
checked = step(OPEN, "Hold the raise to the files the caller named")
fail!("the raise must be checked before the token is used") unless OPEN["steps"].first == checked
fail!("the step that reads the raise must not be given the token") unless
  checked["env"] == (1..4).to_h { |n| ["CHANGES_#{n}", "${{ needs.find.outputs.changes-#{n} }}"] }.merge("FILES" => "${{ inputs.files }}")
holders = OPEN["steps"].select { |item| item.fetch("env", {}).value?(TOKEN) }.map { |item| item["name"] }
fail!("only the steps that call GitHub may hold the token: #{holders}") unless
  holders == ["The token is there and GitHub takes it", "Commit the raise to its branch", "Open or refresh the pull request"]

# Callers pass the token by name and never inherit secrets.
template = YAML.safe_load_file(File.join(ROOT, "templates/update.yml"))
job = template.dig("jobs", "update")
fail!("template: must call reusable-update.yml at the release tag") unless
  job["uses"] == "Get-Sybers/BalrogsGate/.github/workflows/reusable-update.yml@REPLACE_WITH_BALROGSGATE_VERSION"
fail!("template: must pass the token by name and nothing else") unless job["secrets"] == { "UPDATE_PINS_TOKEN" => TOKEN }
fail!("template: must only read contents") unless job["permissions"] == { "contents" => "read" }
events = template["on"] || template[true]
fail!("template: a change to the workflow must run it") unless events.dig("pull_request", "paths") == [".github/workflows/update.yml"]
fail!("template: must start weekly and by hand") unless events.key?("schedule") && events.key?("workflow_dispatch")
own = YAML.safe_load_file(File.join(ROOT, ".github/workflows/update.yml"))
starts = own["on"] || own[true]
fail!("BalrogsGate's own caller must start weekly, by hand, and on a pull request that changes it: #{starts.keys}") unless
  starts.keys.sort == %w[pull_request schedule workflow_dispatch] && starts["pull_request"]["paths"] == [".github/workflows/update.yml", ".github/workflows/reusable-update.yml"]
fail!("BalrogsGate's own caller must run the workflow as the pull request has it") unless own.dig("jobs", "update", "uses") == "./.github/workflows/reusable-update.yml"

# Runs one step's script as GitHub does, in `dir`, with stand-in tools first on the PATH.
def run_step(job, name, dir, env: {}, bin: nil)
  output = File.join(dir, ".github-output")
  File.write(output, "")
  full = { "GITHUB_OUTPUT" => output, "GITHUB_STEP_SUMMARY" => File.join(dir, ".github-summary"), "RUNNER_TEMP" => dir }.merge(env)
  full["PATH"] = "#{bin}:#{ENV.fetch('PATH')}" if bin
  out, err, status = Open3.capture3(full, "bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", step(job, name).fetch("run"), chdir: dir)
  [status.success?, out + err, File.read(output).lines.to_h { |line| line.chomp.split("=", 2) }]
end

def git(dir, *args) = system("git", "-C", dir, *args, out: File::NULL, err: File::NULL) || raise("git #{args.join(' ')} failed")

def repository(files)
  Dir.mktmpdir("update-find-") do |dir|
    git(dir, "init", "--quiet")
    git(dir, "config", "user.name", "CI fixture")
    git(dir, "config", "user.email", "ci-fixture@example.invalid")
    File.write(File.join(dir, ".git/info/exclude"), ".github-output\n.github-summary\n")
    files.each do |path, body|
      FileUtils.mkdir_p(File.join(dir, File.dirname(path)))
      File.write(File.join(dir, path), body)
    end
    git(dir, "add", "-A")
    git(dir, "commit", "-qm", "base")
    yield dir
  end
end

HOOKS = ".pre-commit-config.yaml"
BASE = { HOOKS => "repos: []\n", "requirements.yml" => "collections: []\n", "README.md" => "# R\n" }.freeze
hand_over = ->(dir, files = "") { run_step(FIND, "Hand over what changed", dir, env: { "FILES" => files }) }
whole = ->(written) { written.fetch_values(*PARTS).join }
additions = ->(written) { JSON.parse(whole.call(written)).fetch("additions").to_h { |item| [item["path"], Base64.strict_decode64(item["contents"])] } }

# find: nothing changed, the hooks changed, and a file the caller named changed.
repository(BASE) do |dir|
  ok, out, written = hand_over.call(dir)
  fail!("current pins must say so:\n#{out}") unless ok && written == { "raise" => "false" } && out.include?("Every pin is current.")
  File.write(File.join(dir, HOOKS), "repos: [raised]\n")
  FileUtils.mkdir_p(File.join(dir, "scripts/__pycache__"))
  File.write(File.join(dir, "scripts/__pycache__/upgrade.pyc"), "cache")
  ok, out, written = hand_over.call(dir)
  fail!("a raised hook file must be handed over, and a cache beside it left alone:\n#{out}") unless
    ok && written["raise"] == "true" && additions.call(written) == { HOOKS => "repos: [raised]\n" }
  fail!("the hand-over must be this shape and nothing more") unless JSON.parse(whole.call(written)).keys == ["additions"]
  File.write(File.join(dir, "requirements.yml"), "collections: [raised]\n")
  ok, out, written = hand_over.call(dir)
  fail!("a changed file the caller did not name passed:\n#{out}") if ok || !written.empty?
  fail!("the stray file must be named:\n#{out}") unless out.include?("::error::The updaters changed requirements.yml, which the caller did not name in files.")
  File.write(File.join(dir, "pins.lock"), "new\n")
  ok, out, written = hand_over.call(dir, "  requirements.yml  \n\npins.lock\n")
  fail!("named files must be handed over, a new one too:\n#{out}") unless
    ok && additions.call(written) == { HOOKS => "repos: [raised]\n", "requirements.yml" => "collections: [raised]\n", "pins.lock" => "new\n" }
end

# find: the configuration under .github/ is the one that counts, as everywhere else.
repository(BASE.merge(".github/#{HOOKS}" => "repos: []\n")) do |dir|
  File.write(File.join(dir, ".github", HOOKS), "repos: [raised]\n")
  ok, out, written = hand_over.call(dir)
  fail!("the .github/ configuration must be handed over:\n#{out}") unless ok && additions.call(written) == { ".github/#{HOOKS}" => "repos: [raised]\n" }
  File.write(File.join(dir, HOOKS), "repos: [raised]\n")
  fail!("the shadowed root configuration is not one a raise may change") if hand_over.call(dir).first
end

# find: what a raise may never do.
repository(BASE) do |dir|
  { ".github/workflows/ci.yml" => "a workflow", "../outside" => "a path above the checkout", "/etc/passwd" => "an absolute path" }.each do |path, name|
    ok, out, = hand_over.call(dir, path)
    fail!("#{name} was accepted as a file to raise") if ok || !out.include?("::error::files names a path a raise may never change")
  end
  File.write(File.join(dir, "requirements.yml"), "x" * 300_000)
  ok, out, = hand_over.call(dir, "requirements.yml")
  fail!("a raise too large to hand over passed:\n#{out[0, 300]}") if ok || !out.include?("more than one job can hand to the next")
  FileUtils.rm(File.join(dir, "requirements.yml"))
  ok, out, = hand_over.call(dir, "requirements.yml")
  fail!("a removed pin file passed:\n#{out}") if ok || !out.include?("::error::The updaters removed requirements.yml")
  File.symlink("/etc/hostname", File.join(dir, "requirements.yml"))
  fail!("a pin file turned into a link passed") if hand_over.call(dir, "requirements.yml").first
end
repository(BASE.merge("src/\n::add-mask::x" => "a\n")) do |dir|
  File.write(File.join(dir, "src/\n::add-mask::x"), "b\n")
  ok, out, = hand_over.call(dir)
  fail!("a hostile file name must fail without becoming a workflow command:\n#{out}") unless
    !ok && out.lines.count { |line| line.start_with?("::") } == 1 && out.include?("src/%0A::add-mask::x")
end

# A stand-in gh: it records each call, answers from the test's table and fails on a call it does not know.
# A list of answers is given out in turn, one to each time the call is made.
def gh(dir, answers)
  bin = File.join(dir, "bin")
  FileUtils.mkdir_p(bin)
  File.write(File.join(dir, "answers.json"), JSON.generate(answers))
  File.write(File.join(bin, "gh"), <<~'BASH')
    #!/usr/bin/env bash
    here="$(dirname "$0")/.."
    call="$*"
    printf '%s\n' "$call" >> "$here/calls"
    [[ "$call" == *"--input -"* ]] && cat > "$here/payload.json"
    turn="$(grep -cxF -- "$call" "$here/calls")"
    answer="$(jq -c --arg call "$call" --argjson turn "$turn" '.[$call] // empty | if type == "array" then .[$turn - 1] // empty else . end' "$here/answers.json")"
    if [[ -z "$answer" ]]; then
      echo "gh stand-in: unexpected call: $call" >&2
      exit 97
    fi
    jq -rj '.out // ""' <<< "$answer"
    exit "$(jq -r '.exit // 0' <<< "$answer")"
  BASH
  File.chmod(0o755, File.join(bin, "gh"))
  bin
end

def calls(dir) = File.exist?(File.join(dir, "calls")) ? File.read(File.join(dir, "calls")).lines.map(&:chomp) : []

raise_of = ->(files) { JSON.generate("additions" => files.map { |path, body| { "path" => path, "contents" => Base64.strict_encode64(body) } }) }
GOOD = raise_of.call(HOOKS => "repos: [raised]\n", "requirements.yml" => "collections: [raised]\n")
# The parts as `find` cuts them.
hold = lambda do |dir, changes, files = "requirements.yml"|
  parts = (1..4).to_h { |n| ["CHANGES_#{n}", changes[(n - 1) * 96_000, 96_000].to_s] }
  run_step(OPEN, "Hold the raise to the files the caller named", dir, env: parts.merge("FILES" => files), bin: gh(dir, {}))
end

# open: the raise is held to its shape and to the files the caller named before GitHub hears of it.
Dir.mktmpdir("update-open-") do |dir|
  ok, out, = hold.call(dir, GOOD)
  fail!("a raise of named files was refused:\n#{out}") unless ok && out.include?("The raise changes .pre-commit-config.yaml, requirements.yml.")
  fail!("the checked raise must be kept for the next step") unless JSON.parse(File.read(File.join(dir, "raise.json"))) == JSON.parse(GOOD)
end
# A raise that no single value could hold goes over in parts and arrives whole.
big = { HOOKS => "repos: [raised]\n", "requirements.yml" => "# a long line of a requirements file\n" * 7000 }
repository(BASE) do |dir|
  big.each { |path, body| File.write(File.join(dir, path), body) }
  ok, out, written = hand_over.call(dir, "requirements.yml")
  sizes = written.values_at(*PARTS).map(&:to_s).map(&:size)
  fail!("a large raise must be cut into parts: #{sizes}\n#{out}") unless ok && sizes.first(3) == [96_000] * 3 && sizes.last.between?(1, 96_000)
  Dir.mktmpdir("update-open-") do |other|
    ok, out, = hold.call(other, whole.call(written))
    taken = JSON.parse(File.read(File.join(other, "raise.json")))["additions"].to_h { |item| [item["path"], Base64.strict_decode64(item["contents"])] }
    fail!("a large raise must arrive as it was:\n#{out}") unless ok && taken == big
  end
end
workflow_file = raise_of.call(".github/workflows/ci.yml" => "on: push\n")
{ "nothing" => "", "text that is no JSON" => "raise", "no file at all" => '{"additions":[]}',
  "a removal" => JSON.generate(JSON.parse(GOOD).merge("deletions" => [{ "path" => "README.md" }])),
  "a file the caller did not name" => raise_of.call("README.md" => "x"),
  "a workflow" => workflow_file,
  "contents that are no base64" => '{"additions":[{"path":".pre-commit-config.yaml","contents":"$(id)"}]}',
  "a field beside path and contents" => '{"additions":[{"path":".pre-commit-config.yaml","contents":"eA==","mode":"100755"}]}',
  "one file twice" => '{"additions":[{"path":".pre-commit-config.yaml","contents":"eA=="},{"path":".pre-commit-config.yaml","contents":"eQ=="}]}' }.each do |name, changes|
  Dir.mktmpdir("update-open-") do |dir|
    ok, out, = hold.call(dir, changes, name == "a workflow" ? ".github/workflows/ci.yml" : "requirements.yml")
    fail!("#{name} was accepted as a raise:\n#{out}") if ok
    fail!("#{name} must be refused in so many words:\n#{out}") unless out.include?("::error::What the first job handed over is not a raise of the files the caller named.")
    fail!("#{name}: GitHub was called") unless calls(dir).empty?
  end
end

# open: the commit is made on a scratch branch, and the pull request's branch moves only to a signed commit.
REPO = "octo/repo"
ENVIRONMENT = { "GH_REPO" => REPO, "BASE" => "main", "BRANCH" => "automation/update-pins", "TITLE" => "build(deps): raise pinned tool versions", "GH_TOKEN" => "stand-in" }.freeze
NEXT = "repos/#{REPO}/git/refs/heads/automation/update-pins-next"
commit = lambda do |signed:, branch_exists:, graphql_exit: 0|
  Dir.mktmpdir("update-commit-") do |dir|
    File.write(File.join(dir, "raise.json"), GOOD)
    bin = gh(dir, {
      "api repos/#{REPO}/git/ref/heads/main --jq .object.sha" => { "out" => "#{'b' * 64}\n" },
      "api --method DELETE #{NEXT}" => [{ "exit" => 1 }, {}],
      "api --method POST repos/#{REPO}/git/refs -f ref=refs/heads/automation/update-pins-next -f sha=#{'b' * 64}" => {},
      "api graphql --input - --jq .data.createCommitOnBranch.commit.oid" => { "out" => "#{'c' * 64}\n", "exit" => graphql_exit },
      "api repos/#{REPO}/git/commits/#{'c' * 64} --jq .verification.verified" => { "out" => "#{signed}\n" },
      "api repos/#{REPO}/git/ref/heads/automation/update-pins" => { "exit" => branch_exists ? 0 : 1 },
      "api --method PATCH repos/#{REPO}/git/refs/heads/automation/update-pins -f sha=#{'c' * 64} -F force=true" => {},
      "api --method POST repos/#{REPO}/git/refs -f ref=refs/heads/automation/update-pins -f sha=#{'c' * 64}" => {},
    })
    ok, out, = run_step(OPEN, "Commit the raise to its branch", dir, env: ENVIRONMENT, bin: bin)
    payload = File.exist?(File.join(dir, "payload.json")) ? JSON.parse(File.read(File.join(dir, "payload.json"))) : nil
    [ok, out, calls(dir), payload]
  end
end
start = ["api repos/#{REPO}/git/ref/heads/main --jq .object.sha", "api --method DELETE #{NEXT}",
         "api --method POST repos/#{REPO}/git/refs -f ref=refs/heads/automation/update-pins-next -f sha=#{'b' * 64}",
         "api graphql --input - --jq .data.createCommitOnBranch.commit.oid"].freeze
verify = "api repos/#{REPO}/git/commits/#{'c' * 64} --jq .verification.verified"
look = "api repos/#{REPO}/git/ref/heads/automation/update-pins"

ok, out, made, payload = commit.call(signed: true, branch_exists: true)
fail!("an open pull request must be refreshed in one move:\n#{out}\n#{made}") unless ok && made == start + [verify, look,
  "api --method PATCH repos/#{REPO}/git/refs/heads/automation/update-pins -f sha=#{'c' * 64} -F force=true", "api --method DELETE #{NEXT}"]
input = payload.dig("variables", "input")
fail!("the commit must be made by createCommitOnBranch, which GitHub signs") unless payload["query"].include?("createCommitOnBranch(input: $input)")
fail!("the commit must go on the scratch branch, on top of the default branch: #{input.except('fileChanges')}") unless
  input.slice("branch", "expectedHeadOid", "message") == { "branch" => { "repositoryNameWithOwner" => REPO, "branchName" => "automation/update-pins-next" },
                                                           "expectedHeadOid" => "b" * 64, "message" => { "headline" => ENVIRONMENT["TITLE"] } }
fail!("the commit must hold the checked raise and nothing else") unless input["fileChanges"] == JSON.parse(GOOD)
ok, _, made, = commit.call(signed: true, branch_exists: false)
fail!("a first raise must make the branch: #{made}") unless ok && made == start + [verify, look,
  "api --method POST repos/#{REPO}/git/refs -f ref=refs/heads/automation/update-pins -f sha=#{'c' * 64}", "api --method DELETE #{NEXT}"]
ok, out, made, = commit.call(signed: false, branch_exists: true)
fail!("an unsigned commit passed") if ok
fail!("an unsigned commit must leave the pull request's branch alone and remove the scratch one: #{made}") unless made == start + [verify, "api --method DELETE #{NEXT}"]
fail!("the refusal must be said:\n#{out}") unless out.include?("::error::GitHub did not sign the commit, so the pull request's branch is left as it was.")
ok, _, made, = commit.call(signed: true, branch_exists: true, graphql_exit: 1)
fail!("a commit GitHub refused must stop the job before any branch moves: #{made}") unless !ok && made == start

# open: one pull request, opened or refreshed.
pull_request = lambda do |open_number, command|
  Dir.mktmpdir("update-pr-") do |dir|
    list = "pr list --head automation/update-pins --base main --state open --json number --jq .[0].number // empty"
    body = File.join(dir, "body.md")
    bin = gh(dir, { list => { "out" => open_number.to_s },
                    "pr edit 7 --title #{ENVIRONMENT['TITLE']} --body-file #{body}" => {},
                    "pr create --head automation/update-pins --base main --title #{ENVIRONMENT['TITLE']} --body-file #{body}" => {} })
    ok, out, = run_step(OPEN, "Open or refresh the pull request", dir, env: ENVIRONMENT.merge("COMMAND" => command), bin: bin)
    [ok, out, calls(dir).drop(1), File.read(body)]
  end
end
ok, out, made, body = pull_request.call(nil, "")
fail!("no open pull request: one must be opened:\n#{out}") unless ok && made.size == 1 && made.first.start_with?("pr create --head automation/update-pins --base main")
fail!("the body must say what raised the pins:\n#{body}") unless body.include?("- `prek update --cooldown-days 7`") && !body.include?("the pins of this repository")
ok, out, made, body = pull_request.call(7, "python3 scripts/upgrade_pins.py")
fail!("an open pull request must be refreshed, not doubled:\n#{out}") unless ok && made.size == 1 && made.first.start_with?("pr edit 7 ")
fail!("the body must name the caller's command:\n#{body}") unless body.include?("- `python3 scripts/upgrade_pins.py`: the pins of this repository")
_, _, _, body = pull_request.call(nil, "python3 scripts/upgrade_pins.py\n")
fail!("a line break at the end makes no second line:\n#{body}") unless body.include?("- `python3 scripts/upgrade_pins.py`: the pins of this repository")
_, _, _, body = pull_request.call(nil, "set -e\nfor m in a b; do\n  raise \"$m\"\ndone\n")
fail!("a command of several lines must stand in a block:\n#{body}") unless
  body.include?("- the pins of this repository, by its own command:\n\n  ```sh\n  set -e\n  for m in a b; do\n    raise \"$m\"\n  done\n  ```\n")

# open: what is wrong with the token is said before anything is tried with it.
token = lambda do |value, answer|
  Dir.mktmpdir("update-token-") do |dir|
    bin = gh(dir, { "api --include user" => answer })
    ok, out, = run_step(OPEN, "The token is there and GitHub takes it", dir, env: { "GH_TOKEN" => value, "ENVIRONMENT" => "update-pins" }, bin: bin)
    [ok, out, calls(dir)]
  end
end
headers = ->(expires) { "HTTP/2.0 200 OK\r\n#{expires && "github-authentication-token-expiration: #{expires}\r\n"}content-type: application/json\r\n\r\n{\"login\":\"octo\"}\n" }
ok, out, made = token.call("", {})
fail!("a missing token must be reported without calling GitHub:\n#{out}") unless
  !ok && made.empty? && out.include?("::error::The environment update-pins holds no secret UPDATE_PINS_TOKEN")
ok, out, = token.call("stand-in", { "exit" => 1 })
fail!("a refused token must be reported:\n#{out}") unless !ok && out.include?("::error::GitHub refuses the token in UPDATE_PINS_TOKEN")
ok, out, = token.call("stand-in", { "out" => headers.call(nil) })
fail!("a token with no end date:\n#{out}") unless ok && out.include?("The token has no end date.")
ok, out, = token.call("stand-in", { "out" => headers.call((Time.now.utc + 200 * 86_400 + 43_200).strftime("%Y-%m-%d %H:%M:%S UTC")) })
fail!("a token with months to go:\n#{out}") unless ok && out.include?("The token is good for 200 more days") && !out.include?("::warning::")
ok, out, = token.call("stand-in", { "out" => headers.call((Time.now.utc + 10 * 86_400 + 43_200).strftime("%Y-%m-%d %H:%M:%S UTC")) })
fail!("a token about to run out must warn:\n#{out}") unless ok && out.include?("::warning::UPDATE_PINS_TOKEN runs out in 10 days.")
puts "update workflow: ok"
