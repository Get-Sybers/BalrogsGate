# The rules check (get_sybers.merge.compare_rules): the play reads the rules a
# stand-in for GitHub's API says are in force and has to tell a repository whose
# default branch requires the gate, and whose rule files are in force, from
# every way in which one is not.
require "fileutils"
require "json"
require "open3"
require "socket"
require "tmpdir"
require "yaml"

ROOT = File.expand_path("..", __dir__)
REPO = "octo/repo"
TOKEN = "stand-in-for-the-run-token"

def fail!(message) = raise(message)
def load(path) = YAML.safe_load_file(File.join(ROOT, path))

# Workflows: the reusable one installs the pinned controller as the planner does and only reads.
planner = load(".github/workflows/reusable-changes.yml").dig("jobs", "plan", "steps")
reusable = load(".github/workflows/reusable-rules.yml")
job = reusable.dig("jobs", "rules")
shared = ["Checkout the reviewed controller", "Checkout the candidate as data", "Set up the Ansible controller", "Install pinned Ansible",
          "Require GitHub pins in the Ansible manifest", "Install the controller from its GitHub manifest"]
shared.each do |name|
  theirs = planner.find { |step| step["name"] == name }.except("if")
  fail!("reusable-rules.yml: #{name} must be the planner's own step") unless job["steps"].find { |step| step["name"] == name } == theirs
end
fail!("reusable-rules.yml: the job may read contents and nothing more") unless
  reusable["permissions"] == { "contents" => "none" } && job["permissions"] == { "contents" => "read" }
compare = job["steps"].find { |step| step["name"] == "Compare with Ansible" }
fail!("reusable-rules.yml: the play must run from the installed controller, away from any checkout") unless
  compare["working-directory"] == "${{ runner.temp }}/ansible" && compare["run"].gsub(/[\\\s]+/, " ").strip == %(ansible-playbook -i "$ANSIBLE_HOME/collections/ansible_collections/get_sybers/pull_request/inventory" -i "$ANSIBLE_HOME/collections/ansible_collections/get_sybers/merge/inventory" get_sybers.merge.compare_rules)
{ "ANSIBLE_GATHERING" => "explicit", "ANSIBLE_CACHE_PLUGIN" => "memory", "ANSIBLE_RETRY_FILES_ENABLED" => "false",
  "CI_DEFAULT_BRANCH" => "${{ github.event.repository.default_branch }}", "CI_GITHUB_TOKEN" => "${{ github.token }}" }.each do |key, value|
  fail!("reusable-rules.yml: #{key} must be #{value}") unless compare.dig("env", key) == value
end
cleanup = job["steps"].last
fail!("reusable-rules.yml: the controller must be removed after every run") unless cleanup["if"] == "always()" && cleanup["run"].include?("$RUNNER_TEMP/ansible")
template = load("templates/rules.yml")
fail!("template: must call reusable-rules.yml at the release tag") unless
  template.dig("jobs", "rules", "uses") == "Get-Sybers/BalrogsGate/.github/workflows/reusable-rules.yml@REPLACE_WITH_BALROGSGATE_VERSION"
events = template["on"] || template[true]
fail!("template: must run nightly, by hand and when a rule file changes") unless
  events.key?("schedule") && events.key?("workflow_dispatch") && %w[push pull_request].all? { |event| events.dig(event, "paths") == [".github/rulesets/**"] }
own = load(".github/workflows/rules.yml")
fail!("BalrogsGate's own check must use the play as the checkout has it") unless
  own.dig("jobs", "rules", "steps").last.dig("env", "ANSIBLE_COLLECTIONS_PATH") == "${{ github.workspace }}"
starts = own["on"] || own[true]
fail!("BalrogsGate's own check must run nightly, by hand and when a rule file or the check itself changes") unless
  starts.key?("schedule") && starts.key?("workflow_dispatch") &&
  %w[push pull_request].all? { |event| starts.dig(event, "paths") == [".github/rulesets/**", ".github/workflows/rules.yml"] }

# A stand-in for GitHub's REST API: answers from a table, 404 for anything else, and keeps what it was asked.
def api(routes)
  server = TCPServer.new("127.0.0.1", 0)
  asked = []
  thread = Thread.new do
    loop do
      client = server.accept
      path = client.gets.to_s.split[1]
      headers = {}
      while (line = client.gets) && line != "\r\n"
        key, value = line.chomp.split(": ", 2)
        headers[key.downcase] = value
      end
      asked << [path, headers["authorization"]]
      status, body = routes.fetch(path, [404, { "message" => "Not Found" }])
      text = JSON.generate(body)
      client.write("HTTP/1.1 #{status} Stand-in\r\nContent-Type: application/json\r\nContent-Length: #{text.bytesize}\r\nConnection: close\r\n\r\n#{text}")
      client.close
    end
  end
  yield "http://127.0.0.1:#{server.addr[1]}", asked
ensure
  thread&.kill
  server&.close
end

MAIN = {
  "name" => "protect main", "target" => "branch", "enforcement" => "active",
  "conditions" => { "ref_name" => { "exclude" => [], "include" => ["~DEFAULT_BRANCH"] } }, "bypass_actors" => [],
  "rules" => [{ "type" => "deletion" }, { "type" => "non_fast_forward" },
              { "type" => "pull_request", "parameters" => { "required_approving_review_count" => 1, "require_code_owner_review" => true } },
              { "type" => "required_status_checks",
                "parameters" => { "strict_required_status_checks_policy" => true,
                                  "required_status_checks" => [{ "context" => "all_green", "integration_id" => 15_368 }] } }]
}.freeze
TAGS = { "name" => "tags: immutable", "target" => "tag", "enforcement" => "active",
         "conditions" => { "ref_name" => { "include" => ["refs/tags/v*"], "exclude" => [] } }, "bypass_actors" => [],
         "rules" => [{ "type" => "deletion" }, { "type" => "update" }] }.freeze

def copy(value) = JSON.parse(JSON.generate(value))

# What GitHub says: each ruleset under an id, the list of them, and the rules of the default branch.
def routes(rulesets, visible_bypass: true)
  table = { "/repos/#{REPO}/rulesets?per_page=100&includes_parents=false" =>
              [200, rulesets.each_with_index.map { |ruleset, index| ruleset.slice("name", "target", "enforcement").merge("id" => index + 1) }] }
  rulesets.each_with_index do |ruleset, index|
    seen = visible_bypass ? ruleset : ruleset.except("bypass_actors")
    # GitHub adds fields of its own and parameters a file does not mention.
    seen = copy(seen).merge("id" => index + 1, "source" => REPO, "updated_at" => "2026-12-24T00:00:00Z")
    seen["rules"].each { |rule| rule["parameters"] = rule["parameters"].merge("added_by_github" => false) if rule["parameters"] }
    table["/repos/#{REPO}/rulesets/#{index + 1}"] = [200, seen]
  end
  branch = rulesets.select { |ruleset| ruleset["target"] == "branch" && ruleset["enforcement"] == "active" }
  table["/repos/#{REPO}/rules/branches/main?per_page=100"] =
    [200, branch.each_with_index.flat_map { |ruleset, index| ruleset["rules"].map { |rule| rule.merge("ruleset_id" => index + 1) } }]
  table
end

INVENTORIES = %w[pull_request merge].flat_map { |name| ["-i", File.join(ROOT, "ansible_collections/get_sybers", name, "inventory")] }.freeze
# Runs the play against a checkout that holds `files` as its rule files; returns [passed, what it said, what it asked].
def check(files, in_force, token: TOKEN, visible_bypass: true, table: nil)
  Dir.mktmpdir("rules-check-") do |dir|
    source = File.join(dir, "source")
    FileUtils.mkdir_p(source)
    files.each do |name, body|
      FileUtils.mkdir_p(File.join(source, ".github/rulesets"))
      File.write(File.join(source, ".github/rulesets", name), body.is_a?(String) ? body : JSON.pretty_generate(body))
    end
    File.write(File.join(source, "README.md"), "# fixture\n")
    git = ->(*args) { system("git", "-C", source, *args, out: File::NULL, err: File::NULL) || raise("git #{args.join(' ')} failed") }
    git.call("init", "--quiet")
    git.call("config", "user.name", "CI fixture")
    git.call("config", "user.email", "ci-fixture@example.invalid")
    git.call("add", "-A")
    git.call("commit", "-qm", "fixture")
    api(table || routes(in_force, visible_bypass: visible_bypass)) do |url, asked|
      env = { "ANSIBLE_COLLECTIONS_PATH" => ROOT, "ANSIBLE_COLLECTIONS_SCAN_SYS_PATH" => "false",
              "ANSIBLE_HOME" => File.join(dir, "ansible"), "ANSIBLE_LOCALHOST_WARNING" => "false", "TMPDIR" => dir,
              "CI_SOURCE" => source, "GITHUB_EVENT_NAME" => "schedule", "GITHUB_REF" => "refs/heads/main",
              "GITHUB_SHA" => `git -C #{source} rev-parse HEAD`.strip, "GITHUB_REPOSITORY" => REPO, "GITHUB_API_URL" => url,
              "CI_DEFAULT_BRANCH" => "main", "CI_GITHUB_TOKEN" => token, "CI_VAULT_FILE" => "", "CI_BEFORE" => "", "CI_PR_NUMBER" => "",
              "http_proxy" => "", "https_proxy" => "", "no_proxy" => "127.0.0.1" }
      out, err, status = Open3.capture3(env, "ansible-playbook", "-vvv", *INVENTORIES, "get_sybers.merge.compare_rules", chdir: dir)
      said = (out + err)[/Action failed: (\d+ difference\(s\).*?this check changes nothing\.)/m, 1].to_s
      [status.success?, said, asked, out + err]
    end
  end
end

def passes!(name, *args, **options)
  ok, _, asked, out = check(*args, **options)
  fail!("#{name} failed:\n#{out[-1500..]}") unless ok
  fail!("#{name}: the token reached the log") if out.include?(TOKEN)
  asked
end

def differs!(name, expected, *args, **options)
  ok, said, _, out = check(*args, **options)
  fail!("#{name} passed") if ok
  fail!("#{name}: the token reached the log") if out.include?(TOKEN)
  fail!("#{name} must be said as #{expected.inspect}; the play said: #{said.inspect}\n#{out[-800..] if said.empty?}") unless
    said.start_with?("#{expected.size} difference(s)") && expected.all? { |text| said.include?(text) }
end

both = { "main.json" => MAIN, "tags.json" => TAGS }

# In force as the files have it, with what GitHub adds on its own beside it.
asked = passes!("rules in force as the files have them", both, [MAIN, TAGS])
fail!("the run's token must go with every request, as a bearer token: #{asked}") unless asked.size == 4 && asked.all? { |_, sent| sent == "Bearer #{TOKEN}" }
asked = passes!("a public repository read without a token", both, [MAIN, TAGS], token: "")
fail!("no token: no authorization may be sent") unless asked.all? { |_, sent| sent.nil? }
asked = passes!("a repository that keeps no rule files", {}, [MAIN])
fail!("with no rule files only the default branch's rules are read: #{asked}") unless asked.map(&:first) == ["/repos/#{REPO}/rules/branches/main?per_page=100"]
# A token that is no administrator's is not shown the bypass actors: they are left out, not held against the file.
passes!("bypass actors the token cannot see", both, [MAIN, TAGS], visible_bypass: false)

# The gate is not required.
no_gate = "the default branch main does not require the status check all_green from GitHub Actions"
differs!("a repository with no ruleset at all", [no_gate], {}, [])
other_app = copy(MAIN).tap { |ruleset| ruleset["rules"].last["parameters"]["required_status_checks"] = [{ "context" => "all_green", "integration_id" => 1 }] }
differs!("all_green required from another app", [no_gate], {}, [other_app])
other_check = copy(MAIN).tap { |ruleset| ruleset["rules"].last["parameters"]["required_status_checks"] = [{ "context" => "lint", "integration_id" => 15_368 }] }
differs!("another check required in its place", [no_gate], {}, [other_check])
differs!("a ruleset that is switched off", [no_gate], {}, [MAIN.merge("enforcement" => "disabled")])

# A rule file is not what is in force.
differs!("a rule file whose ruleset does not exist", ['tags.json: no ruleset named "tags: immutable" is in force'], both, [MAIN])
loose = copy(MAIN).tap do |ruleset|
  ruleset["rules"].reject! { |rule| rule["type"] == "deletion" }
  ruleset["rules"] << { "type" => "required_signatures" }
  ruleset["rules"][1]["parameters"].merge!("required_approving_review_count" => 0, "require_code_owner_review" => false)
  ruleset["bypass_actors"] = [{ "actor_id" => 5, "actor_type" => "RepositoryRole", "bypass_mode" => "always" }]
  ruleset["conditions"]["ref_name"]["include"] = ["refs/heads/release"]
end
differs!("a ruleset in force that drifted from its file",
         ["main.json: the ruleset in force differs in conditions", "main.json: the ruleset in force differs in bypass_actors",
          "main.json: in force and not in the file: required_signatures", "main.json: in the file and not in force: deletion",
          "main.json: the rule pull_request in force differs in required_approving_review_count, require_code_owner_review"],
         both, [loose, TAGS])

# Nothing that cannot be read passes, and what is said of a failed read holds no detail of the request.
ok, said, _, out = check(both, [MAIN, TAGS], table: {})
fail!("an API that answers 404 passed") if ok || !said.empty?
fail!("a failed read must be reported in the play's own words:\n#{out[-600..]}") unless out.include?("could not be read, so nothing is known about them")
fail!("the token reached the log of a failed read") if out.include?(TOKEN)
ok, = check({ "main.json" => "not JSON" }, [MAIN])
fail!("a rule file that is no JSON passed") if ok
ok, _, _, out = check({ "main.json" => { "rules" => [] } }, [MAIN])
fail!("a rule file with no name passed") if ok || !out.include?("main.json is not a ruleset")
puts "rules check: ok"
