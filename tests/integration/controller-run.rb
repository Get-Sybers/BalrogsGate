# reusable-release.yml and reusable-rules.yml from their first step to their last, for a caller that is made from the
# templates. Every step of every job runs in order as it is written, with the environment that the workflow gives it. The
# collections are installed from Git and the plays are run with Ansible, both for real. A stand-in has the place of GitHub:
# its repositories are folders here, its artifacts are kept between the jobs, and its API answers what a case says.
require "fileutils"
require "json"
require "open3"
require "socket"
require "tmpdir"
require "yaml"
require_relative "../support/expression"

ROOT = File.expand_path("../..", __dir__)
TAG = "v1.2.3"
HUB = "https://github.com/Get-Sybers/BalrogsGate.git"
def fail!(message) = raise(message)
def workflow(name) = YAML.safe_load_file(File.join(ROOT, ".github/workflows/reusable-#{name}.yml"))
def git(dir, *args)
  out, status = Open3.capture2e("git", "-C", dir, "-c", "user.name=CI", "-c", "user.email=ci@example.invalid", "-c", "commit.gpgsign=false", "-c", "tag.gpgsign=false", *args)
  status.success? ? out.strip : fail!("git #{args.join(' ')}: #{out}")
end

# A machine with BalrogsGate at a release, and a caller whose adapters write down that they were called.
class Machine
  attr_reader :dir, :calls, :said

  def initialize(dir, manifest: nil, files: {})
    @dir = dir
    @calls = File.join(dir, "calls")
    @hub = File.join(dir, "hub")
    @caller = File.join(dir, "caller")
    [@hub, @caller, File.join(dir, "bin")].each { |folder| FileUtils.mkdir_p(folder) }
    File.write(@calls, "")
    FileUtils.cp_r(File.join(ROOT, "ansible_collections"), @hub)
    FileUtils.rm_rf(Dir[File.join(@hub, "ansible_collections/get_sybers/*/{.ansible,.tox}")])
    commit(@hub)
    git(@hub, "tag", TAG)
    template = %w[requirements.yml requirements.txt].to_h { |file| [".github/ci-deployment/#{file}", File.read(File.join(ROOT, "templates/ci-deployment", file)).gsub("REPLACE_WITH_BALROGSGATE_VERSION", TAG)] }
    template[".github/ci-deployment/requirements.yml"] = manifest if manifest
    adapters = { "lint" => "", "test" => "", "build" => "mkdir -p dist/.meta; echo built > dist/tool; echo x > dist/.meta/info", "deploy" => "cat \"$RELEASE_ARTIFACT_PATH/tool\" >> \"$CALLS\"; test -f \"$RELEASE_ARTIFACT_PATH/.meta/info\"" }
    adapters = adapters.to_h { |name, body| [".github/scripts/#{name}.sh", "echo \"#{name} ${DEPLOY_ENV:-}\" >> \"$CALLS\"\n#{body}\n"] }
    template.merge(adapters, files).each do |path, body|
      FileUtils.mkdir_p(File.join(@caller, File.dirname(path)))
      File.write(File.join(@caller, path), body)
    end
    commit(@caller)
    # What is pinned is what the machine of the tests has, so pip only has to be asked for the right file.
    File.write(File.join(dir, "bin/pip"), "#!/bin/sh\n[ \"$1 $2 $3\" = 'install --require-hashes -r' ] && [ -s \"$4\" ] && echo \"pip $4\" >> \"$CALLS\"\n", perm: 0o755)
  end

  def commit(folder)
    git(folder, "init", "-q", "-b", "main")
    git(folder, "add", "-A", "--force")
    git(folder, "commit", "-q", "-m", "x")
  end

  def sha = git(@caller, "rev-parse", "HEAD")
  def tag(name) = git(@caller, "tag", name)

  # Runs the jobs in the order of the file. Returns { job => how it ended }.
  def run(flow, github, inputs: {}, secrets: {}, env: {})
    values = (flow["on"] || flow[true]).dig("workflow_call", "inputs").to_h.transform_values { |input| input["default"] }.merge(inputs)
    @said = +""
    flow.fetch("jobs").each_with_object({}) do |(id, job), ended|
      before = Array(job["needs"]).map { |name| ended.fetch(name) }
      ended[id] = before.all?("success") ? run_job(id, job, { "github" => github, "inputs" => values, "secrets" => { "ANSIBLE_VAULT_PASSWORD" => "" }.merge(secrets) }, env) : "skipped"
    end
  end

  private

  def run_job(id, job, context, env)
    space, temp = %w[work temp].map { |name| FileUtils.mkdir_p(File.join(@dir, "#{name}-#{id}")).first }
    # The runner makes this folder with its first use of Ansible; a working-directory has to be there.
    context = context.merge("github" => context["github"].merge("workspace" => space, "token" => "a-token"), "runner" => { "temp" => temp }, "steps" => {})
    failed = false
    job.fetch("steps").each do |step|
      asked = Expression.new(context, "success" => !failed, "failure" => failed)
      next unless asked.runs?(step["if"])
      ok = step["uses"] ? action(step["uses"], (step["with"] || {}).transform_values { |text| asked.fill(text) }, space, context) : shell(step, asked, space, temp, context, env)
      failed ||= !ok
    end
    failed ? "failure" : "success"
  end

  def shell(step, asked, space, temp, context, env)
    github = context["github"]
    given = (step["env"] || {}).transform_values { |text| asked.fill(text).to_s }
    at = File.expand_path(asked.fill(step["working-directory"] || "."), space)
    full = { "HOME" => @dir, "LANG" => "C.UTF-8", "PATH" => "#{@dir}/bin:#{ENV.fetch('PATH')}", "CALLS" => @calls, "RUNNER_TEMP" => temp, "GITHUB_STEP_SUMMARY" => File.join(temp, "summary"),
             "GITHUB_WORKSPACE" => space, "GITHUB_REPOSITORY" => "octo/repo", "GITHUB_EVENT_NAME" => github["event_name"], "GITHUB_REF" => github["ref"], "GITHUB_SHA" => github["sha"],
             "GITHUB_REF_PROTECTED" => "true", "CI_GITHUB_TOKEN" => nil, "GH_TOKEN" => nil, "http_proxy" => "", "https_proxy" => "", "no_proxy" => "127.0.0.1", "TMPDIR" => @dir,
             "GIT_CONFIG_COUNT" => "1", "GIT_CONFIG_KEY_0" => "url.file://#{@hub}.insteadOf", "GIT_CONFIG_VALUE_0" => HUB }.merge(env, given)
    out, status = Open3.capture2e(full, "bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", step.fetch("run"), chdir: at)
    @said << "== #{step['name']}: #{status.success? ? 'ok' : 'failed'}\n#{out}"
    status.success?
  end

  # The actions that the two workflows use, as far as they use them. Another one is refused.
  def action(name, with, space, context)
    kept = File.join(@dir, "artifact-#{with['name']}")
    case name[/\A[^@]+/]
    when "actions/checkout"
      place = File.expand_path(with["path"] || ".", space)
      _, status = Open3.capture2e("git", "clone", "-q", @caller, place)
      git(place, "checkout", "-q", "--detach", with["ref"].to_s.empty? ? context["github"]["sha"] : with["ref"].sub(%r{\Arefs/heads/}, "origin/"))
      fail!("a checkout keeps its credentials") unless with["persist-credentials"] == false && status.success?
    when "actions/setup-python" then fail!("the controller runs on Python 3.12") unless with["python-version"] == "3.12"
    when "actions/upload-artifact"
      # A file that is not zipped is called what it is called, whatever `name` says.
      fail!("one file, by its own name: #{with}") unless with["archive"] == false && File.basename(with["path"]) == with["name"]
      FileUtils.mkdir_p(kept)
      FileUtils.cp(with["path"], kept)
      yield_artifact(kept)
    when "actions/download-artifact"
      FileUtils.mkdir_p(with["path"])
      FileUtils.cp_r(File.join(kept, "."), with["path"])
    else fail!("the test does not know #{name}")
    end
    true
  end

  def yield_artifact(folder) = @tamper&.call(folder)

  public

  def tamper(&block) = @tamper = block
end

def on_a_machine(**options)
  Dir.mktmpdir("controller-run-") { |dir| yield Machine.new(File.realpath(dir), **options) }
end

OLD = <<~YAML
  collections:
    - name: git+https://github.com/Get-Sybers/BalrogsGate.git#/.github/ci-deployment/ansible_collections/get_sybers/ci_deployment/
      type: git
      version: v0.9.0
  roles: []
YAML
TOLD = "::error file=.github/ci-deployment/requirements.yml::get_sybers.ci_deployment is gone. Name git+#{HUB}#/ansible_collections/get_sybers/ there"

# ---- a staged release
RELEASE = workflow("release")
INPUTS = { "artifact-path" => "dist/", "ansible-preflight" => true }.freeze
release = lambda do |machine, ref: "refs/tags/v2.0.0", event: "push", env: {}|
  machine.tag("v2.0.0")
  machine.run(RELEASE, { "event_name" => event, "ref" => ref, "sha" => machine.sha, "event" => { "before" => "" } }, inputs: INPUTS, env: env)
end
stopped = { "lint" => "failure", "test" => "skipped", "build" => "skipped", "deploy-staging" => "skipped", "deploy-production" => "skipped" }

on_a_machine do |machine|
  ended = release.call(machine)
  fail!("a release does not come through: #{ended}\n#{machine.said}") unless ended.values.uniq == ["success"] && ended.keys == stopped.keys
  fail!("what was called: #{File.read(machine.calls)}") unless File.readlines(machine.calls, chomp: true) == ["pip requirements.txt", "lint ", "test ", "build ", "deploy staging", "built", "deploy production", "built"]
  fail!("the controller stays on the machine") if Dir.exist?(File.join(machine.dir, "temp-lint/ansible"))
end
on_a_machine do |machine|
  ended = release.call(machine, env: { "GITHUB_REF_PROTECTED" => "false" })
  fail!("a tag that anybody can move is released: #{ended}") unless ended == stopped && machine.said.include?("A staged release needs a protected v-tag push")
  fail!("the controller stays after a refusal") if Dir.exist?(File.join(machine.dir, "temp-lint/ansible"))
end
on_a_machine(manifest: OLD) do |machine|
  ended = release.call(machine)
  fail!("a release with the manifest of before: #{ended}\n#{machine.said}") unless ended == stopped && machine.said.include?(TOLD)
end
on_a_machine do |machine|
  machine.tamper do |folder|
    system("tar", "-xf", "release-artifact.tar", chdir: folder, exception: true)
    File.write(File.join(folder, "SHA256SUMS"), File.read(File.join(folder, "SHA256SUMS")).tr("0-9", "1-90"))
    system("tar", "-cf", "release-artifact.tar", "payload", "SHA256SUMS", chdir: folder, exception: true)
  end
  ended = release.call(machine)
  fail!("an artifact that is not what was built is deployed: #{ended}") unless ended == stopped.merge("lint" => "success", "test" => "success", "build" => "success", "deploy-staging" => "failure") && !File.read(machine.calls).include?("deploy")
end

# ---- the check of the rules
RULES = workflow("rules")
def api(answer)
  server = TCPServer.new("127.0.0.1", 0)
  asked = []
  thread = Thread.new do
    while (client = server.accept)
      asked << client.gets.to_s.split[1]
      token = nil
      while (line = client.gets) && line != "\r\n" do token = line[/\Aauthorization: (.*)\r/i, 1] || token end
      asked[-1] = [asked[-1], token]
      body = JSON.generate(answer)
      client.write("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: #{body.bytesize}\r\nConnection: close\r\n\r\n#{body}")
      client.close
    end
  end
  yield "http://127.0.0.1:#{server.addr[1]}", asked
ensure
  thread&.kill
  server&.close
end
GATE = [{ "type" => "required_status_checks", "parameters" => { "required_status_checks" => [{ "context" => "all_green", "integration_id" => 15_368 }] } }].freeze
rules = lambda do |machine, url|
  github = { "event_name" => "schedule", "ref" => "refs/heads/main", "sha" => machine.sha,
             "event" => { "before" => "", "repository" => { "default_branch" => "main" }, "pull_request" => { "number" => "", "base" => { "sha" => "", "ref" => "" }, "head" => { "sha" => "" } } } }
  machine.run(RULES, github, env: { "GITHUB_API_URL" => url })
end
cleaned = ->(machine) { Dir.exist?(File.join(machine.dir, "temp-rules/ansible")) || Dir.exist?(File.join(machine.dir, "work-rules/ci-controller")) }

on_a_machine do |machine|
  api(GATE) do |url, asked|
    ended = rules.call(machine, url)
    fail!("the rules are in force, and the check fails: #{ended}\n#{machine.said}") unless ended == { "rules" => "success" }
    fail!("GitHub was asked: #{asked}") unless asked == [["/repos/octo/repo/rules/branches/main?per_page=100", "Bearer a-token"]]
    fail!("the controller stays on the machine") if cleaned.call(machine)
  end
end
on_a_machine do |machine|
  api([]) do |url, _|
    ended = rules.call(machine, url)
    fail!("nothing is required, and the check passes: #{ended}") unless ended == { "rules" => "failure" } && machine.said.gsub(/\s+/, " ").include?("does not require the status check all_green")
    fail!("the token is in the log, or the controller stays after a failure") if machine.said.include?("a-token") || cleaned.call(machine)
  end
end
on_a_machine(manifest: OLD) do |machine|
  api(GATE) do |url, asked|
    fail!("the manifest of before") unless rules.call(machine, url) == { "rules" => "failure" } && machine.said.include?(TOLD) && asked.empty?
  end
end
puts "controller run: ok"
