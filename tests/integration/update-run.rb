# reusable-update.yml from its first step to the opened pull request. Every step of both jobs
# runs in order, each with the environment the workflow gives it: what one step or job hands to
# the next goes through the expressions as they are written there. pip, prek and GitHub are
# stand-ins, and GitHub's keeps its branches, commits and pull requests from call to call.
require "base64"
require "fileutils"
require "json"
require "open3"
require "tmpdir"
require "yaml"

ROOT = File.expand_path("../..", __dir__)
WORKFLOW = YAML.safe_load_file(File.join(ROOT, ".github/workflows/reusable-update.yml"))
INPUTS = (WORKFLOW["on"] || WORKFLOW[true]).dig("workflow_call", "inputs")
JOBS = WORKFLOW.fetch("jobs")

def fail!(message) = raise(message)

# ${{ a.b.c }}, looked up as GitHub does, except that a name nothing defines is an error here and
# not an empty text: that is how a mistyped output would pass unseen.
def value(name, context)
  name.split(".").reduce(context) do |at, key|
    fail!("the workflow uses #{name}, which nothing defines") unless at.is_a?(Hash) && at.key?(key)
    at[key]
  end
end

def fill(text, context) = text.to_s.gsub(/\$\{\{\s*([\w.-]+)\s*\}\}/) { value(Regexp.last_match(1), context).to_s }

# The conditions this workflow has: comparisons with a text, joined by &&.
def holds?(condition, context)
  condition.to_s.split("&&").all? do |part|
    match = part.strip.match(/\A([\w.-]+) (==|!=) '([^']*)'\z/) || fail!("a condition this test cannot read: #{part}")
    (value(match[1], context).to_s == match[3]) == (match[2] == "==")
  end
end

# Runs a job's steps in `dir` and returns the job's outputs.
def run_job(job, dir, home, context)
  temp = FileUtils.mkdir_p(File.join(home, "temp-#{File.basename(dir)}")).first
  path = File.join(temp, "path")
  FileUtils.touch(path)
  context = context.merge("steps" => {})
  job.fetch("steps").each do |step|
    if step.key?("uses")
      fail!("#{step['uses']}: no action but the checkout may run in this workflow") unless step["uses"].start_with?("actions/checkout@")
      next
    end
    next unless holds?(step["if"], context)
    output = File.join(temp, "output")
    File.write(output, "")
    given = [WORKFLOW["env"], job["env"], step["env"]].compact.reduce(:merge).transform_values { |text| fill(text, context) }
    env = { "HOME" => home, "RUNNER_TEMP" => temp, "GITHUB_OUTPUT" => output, "GITHUB_PATH" => path, "GITHUB_STEP_SUMMARY" => File.join(temp, "summary"),
            "GH_TOKEN" => nil, "GITHUB_TOKEN" => nil, "STATE" => File.join(home, "github.json"),
            "PATH" => (File.readlines(path, chomp: true).reverse + [File.join(home, "bin"), ENV.fetch("PATH")]).join(":") }.merge(given)
    out, status = Open3.capture2e(env, "bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", step.fetch("run"), chdir: dir)
    fail!("#{step['name']} failed:\n#{out}") unless status.success?
    written = File.readlines(output, chomp: true).to_h { |line| line.split("=", 2) }
    context["steps"][step["id"]] = { "outputs" => written } if step.key?("id")
  end
  # An output a step had no reason to write is empty, one that no step ever writes is a mistake.
  (job["outputs"] || {}).transform_values do |text|
    id, name = text.match(/\A\$\{\{ steps\.([\w-]+)\.outputs\.([\w-]+) \}\}\z/).captures
    source = job["steps"].find { |step| step["id"] == id }
    fail!("no step #{id} writes #{name}") unless source && source["run"].match?(/#{Regexp.escape(name.sub(/\d+\z/, ""))}(\$n|\d*)=/)
    context.dig("steps", id, "outputs", name).to_s
  end
end

# GitHub as the workflow sees it through gh. Reading takes any of the two tokens, everything else the owner's.
GH = <<~'STANDIN'
  #!/usr/bin/env ruby
  require "digest"
  require "json"
  require "open3"
  state = JSON.parse(File.read(ENV.fetch("STATE")))
  token = ENV["GH_TOKEN"] || ENV["GITHUB_TOKEN"]
  args = ARGV.dup
  jq = args.index("--jq")&.then { |at| args.slice!(at, 2).last }
  owner = -> { token == "owners-token" || abort("gh stand-in: the owner's token is needed for #{ARGV.join(' ')}") }
  refuse = ->(why) { abort("gh stand-in: #{why}: #{ARGV.join(' ')}") }
  fields = args.each_cons(2).select { |flag, _| %w[-f -F].include?(flag) }.to_h { |_, text| text.split("=", 2) }
  option = ->(name) { args[args.index("--#{name}") + 1] }
  refs = state["refs"]
  repo = "repos/octo/repo"
  answer =
    case args.join(" ")
    when "api --include user"
      owner.call
      puts "HTTP/2.0 200 OK\r\n\r\n{\"login\":\"octo\"}"
    when "api repos/other/tool/releases/latest"
      token || refuse.call("no token")
      { "tag_name" => state["tool"] }
    when %r{\Aapi #{repo}/git/ref/heads/(\S+)\z}
      { "object" => { "sha" => refs[$1] || refuse.call("no such branch") } }
    when %r{\Aapi --method DELETE #{repo}/git/refs/heads/(\S+)\z}
      owner.call
      refs.delete($1) || refuse.call("no such branch")
      nil
    when %r{\Aapi --method POST #{repo}/git/refs }
      owner.call
      name = fields["ref"].delete_prefix("refs/heads/")
      refuse.call("the branch exists") if refs.key?(name)
      refuse.call("no such commit") unless state["commits"].key?(fields["sha"])
      refs[name] = fields["sha"]
      nil
    when %r{\Aapi --method PATCH #{repo}/git/refs/heads/(\S+) }
      owner.call
      refuse.call("no such branch") unless refs.key?($1)
      refuse.call("not forced") unless fields["force"] == "true"
      refs[$1] = fields["sha"]
      nil
    when "api graphql --input -"
      owner.call
      input = JSON.parse($stdin.read).dig("variables", "input")
      branch = input.dig("branch", "branchName")
      refuse.call("another repository") unless input.dig("branch", "repositoryNameWithOwner") == "octo/repo"
      refuse.call("the branch has moved") unless refs[branch] == input["expectedHeadOid"]
      commit = { "parent" => refs[branch], "title" => input.dig("message", "headline"), "files" => input.dig("fileChanges", "additions").to_h { |file| file.values_at("path", "contents") } }
      refs[branch] = Digest::SHA256.hexdigest(JSON.generate(commit))
      state["commits"][refs[branch]] = commit
      { "data" => { "createCommitOnBranch" => { "commit" => { "oid" => refs[branch] } } } }
    when %r{\Aapi #{repo}/git/commits/(\h+)\z}
      { "verification" => { "verified" => state["commits"].key?($1) } }
    when /\Apr list /
      state["pulls"].select { |pull| pull["open"] && pull["head"] == option.call("head") && pull["base"] == option.call("base") }.map { |pull| { "number" => pull["number"] } }
    when /\Apr (create|edit) /
      owner.call
      text = { "title" => option.call("title"), "body" => File.read(option.call("body-file")) }
      if $1 == "create"
        refuse.call("no such branch") unless refs.key?(option.call("head"))
        state["pulls"] << text.merge("number" => state["pulls"].size + 1, "open" => true, "head" => option.call("head"), "base" => option.call("base"))
      else
        state["pulls"].find { |pull| pull["number"] == args[2].to_i }.merge!(text)
      end
      nil
    else refuse.call("a call this test does not know")
    end
  File.write(ENV.fetch("STATE"), JSON.generate(state))
  answer = Open3.capture2("jq", "-r", jq, stdin_data: JSON.generate(answer)).first if answer && jq
  print(answer.is_a?(String) ? answer : JSON.generate(answer)) if answer
STANDIN
# pip puts prek where a user's installation goes, and prek raises the one hook there is.
PYTHON = <<~'STANDIN'
  #!/usr/bin/env bash
  [[ "${*:1:5}" == "-m pip install --user --require-hashes" && "$6" == -r ]] || { echo "python3 stand-in: $*" >&2; exit 97; }
  grep -qE '^prek==[0-9.]+ ' "$7" && grep -q -- '--hash=sha256:' "$7" || exit 98
  mkdir -p "$HOME/.local/bin"
  printf '%s\n' '#!/usr/bin/env bash' '[[ "$1 $2 $4 $5" == "update --config --cooldown-days 7" ]] || exit 97' \
    'sed -i "s/^rev: .*/rev: $(jq -r .hook "$STATE")/" "$3"' > "$HOME/.local/bin/prek"
  chmod +x "$HOME/.local/bin/prek"
STANDIN

COMMAND = <<~'SHELL'
  set -e
  latest="$(gh api repos/other/tool/releases/latest --jq .tag_name)"
  sed -i "s/^tool: .*/tool: $latest/" pins/tool.yml
SHELL
HOOKS = ".github/.pre-commit-config.yaml"
BRANCH = "automation/update-pins"

Dir.mktmpdir("update-run-") do |home|
  FileUtils.mkdir_p(File.join(home, "bin"))
  { "gh" => GH, "python3" => PYTHON }.each do |name, text|
    File.write(File.join(home, "bin", name), text)
    File.chmod(0o755, File.join(home, "bin", name))
  end
  store = File.join(home, "github.json")
  github = -> { JSON.parse(File.read(store)) }
  git = ->(dir, *args) { system("git", "-C", dir, "-c", "user.name=t", "-c", "user.email=t@example.invalid", *args, out: File::NULL, exception: true) }
  runs = 0
  # One start of the workflow: a fresh checkout of `files`, both jobs, and whether the second ran.
  start = lambda do |files, event: "schedule", command: COMMAND, named: "pins/tool.yml\n"|
    checkout = FileUtils.mkdir_p(File.join(home, "find-#{runs += 1}")).first
    files.each { |path, body| FileUtils.mkdir_p(File.dirname(File.join(checkout, path))) && File.write(File.join(checkout, path), body) }
    git.call(checkout, "init", "--quiet")
    git.call(checkout, "add", "-A")
    git.call(checkout, "commit", "-qm", "main")
    context = { "inputs" => INPUTS.transform_values { |input| input["default"] }.merge("command" => command, "files" => named), "secrets" => { "UPDATE_PINS_TOKEN" => "owners-token" },
                "github" => { "token" => "jobs-token", "repository" => "octo/repo", "event_name" => event, "event" => { "repository" => { "default_branch" => "main" } } } }
    outputs = run_job(JOBS["find"], checkout, home, context)
    context = context.merge("needs" => { "find" => { "outputs" => outputs } })
    next false unless holds?(JOBS["open"]["if"], context)
    run_job(JOBS["open"], FileUtils.mkdir_p(File.join(home, "open-#{runs}")).first, home, context)
    true
  end
  main = ->(letter) { letter * 64 }
  files = { HOOKS => "rev: v1\n", "pins/tool.yml" => "tool: v1.0.0\n", "README.md" => "# R\n" }
  raised = ->(commit) { commit["files"].transform_values { |text| Base64.strict_decode64(text) } }
  File.write(store, JSON.generate("tool" => "v1.1.0", "hook" => "v2", "refs" => { "main" => main.call("a") }, "commits" => { main.call("a") => {}, main.call("b") => {} }, "pulls" => []))

  # A pull request runs the updaters and opens nothing.
  before = github.call
  fail!("a pull request must not start the second job") if start.call(files, event: "pull_request")
  fail!("a pull request changed something on GitHub") unless github.call == before

  # The first raise: one signed commit on main, one pull request, and no scratch branch left.
  fail!("a raise must start the second job") unless start.call(files)
  now = github.call
  commit = now["commits"][now["refs"][BRANCH]]
  fail!("the branches after the first raise: #{now['refs']}") unless now["refs"].keys.sort == [BRANCH, "main"].sort && now["refs"]["main"] == main.call("a")
  fail!("the raise must stand on main: #{commit}") unless commit["parent"] == main.call("a") && commit["title"] == JOBS["open"]["env"]["TITLE"]
  fail!("the raise must hold what the updaters changed and nothing else: #{raised.call(commit)}") unless raised.call(commit) == { HOOKS => "rev: v2\n", "pins/tool.yml" => "tool: v1.1.0\n" }
  pull = now["pulls"].first
  fail!("one pull request must be open: #{now['pulls']}") unless now["pulls"].size == 1 && pull.slice("head", "base", "title") == { "head" => BRANCH, "base" => "main", "title" => JOBS["open"]["env"]["TITLE"] }
  fail!("the pull request must show the command:\n#{pull['body']}") unless pull["body"].include?("  ```sh\n  set -e\n  latest=")

  # A week later main has moved and the tool too: the same pull request, its branch rebuilt on the new main.
  File.write(store, JSON.generate(now.merge("tool" => "v1.2.0", "refs" => now["refs"].merge("main" => main.call("b")))))
  start.call(files)
  now = github.call
  commit = now["commits"][now["refs"][BRANCH]]
  fail!("the refreshed raise must stand on the new main: #{commit}") unless commit["parent"] == main.call("b") && raised.call(commit)["pins/tool.yml"] == "tool: v1.2.0\n"
  fail!("the open pull request must be refreshed, not doubled: #{now['pulls'].size}") unless now["pulls"].size == 1 && now["refs"].size == 2

  # A raise that takes all four parts arrives as it was.
  long = "tool: v1.0.0\n#{'# a long line of a pin file' * 10_000}\n"
  start.call(files.merge("pins/tool.yml" => long))
  now = github.call
  arrived = raised.call(now["commits"][now["refs"][BRANCH]])["pins/tool.yml"]
  fail!("a large raise must arrive whole: #{arrived.size} of #{long.size}") unless arrived == long.sub("v1.0.0", "v1.2.0") && Base64.strict_encode64(long).size > 3 * 96_000

  # Nothing to raise: the second job does not start.
  before = github.call
  fail!("current pins must not start the second job") if start.call(files.merge(HOOKS => "rev: v2\n", "pins/tool.yml" => "tool: v1.2.0\n"))
  fail!("current pins changed something on GitHub") unless github.call == before

  # A caller without a command raises the hooks alone.
  start.call(files, command: "", named: "")
  now = github.call
  fail!("without a command only the hooks are raised") unless raised.call(now["commits"][now["refs"][BRANCH]]) == { HOOKS => "rev: v2\n" }
end

puts "update run: ok"
