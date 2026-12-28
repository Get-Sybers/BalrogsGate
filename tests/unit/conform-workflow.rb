# The conform gate runs one target of the caller's Makefile, after installing what the caller names.
# The steps are run here against stand-in tools that write down how they were called.
require "fileutils"
require "open3"
require "tmpdir"
require "yaml"

ROOT = File.expand_path("../..", __dir__)
WORKFLOW = YAML.safe_load_file(File.join(ROOT, ".github/workflows/reusable-conform.yml"))
JOB = WORKFLOW.dig("jobs", "conform")
STEPS = JOB.fetch("steps")
INPUTS = (WORKFLOW["on"] || WORKFLOW[true]).dig("workflow_call", "inputs")

def fail!(message) = raise(message)
def step(name) = STEPS.find { |item| item["name"] == name } || fail!("no step #{name}")

fail!("the gate must only read contents") unless WORKFLOW["permissions"] == { "contents" => "none" } && JOB["permissions"] == { "contents" => "read" }
fail!("nothing may be installed unless the caller names it") unless %w[python python-requirements ansible-requirements].all? { |name| INPUTS.dig(name, "default") == "" }
fail!("the caller must be able to bound the time") unless INPUTS.dig("timeout-minutes", "type") == "number" && JOB["timeout-minutes"] == "${{ inputs.timeout-minutes }}"
STEPS.each { |item| fail!("#{item['name']}: an input must reach a script through env") if item["run"].to_s.include?("${{") }
order = ["Set up Python", "Install the Python requirements", "Install the Ansible collections", "Gate"].map { |name| STEPS.index(step(name)) }
fail!("the installs must come in order, before the gate") unless order == order.sort && order.last == STEPS.size - 1
{ "Set up Python" => "inputs.python != ''", "Install the Python requirements" => "inputs.python-requirements != ''",
  "Install the Ansible collections" => "inputs.ansible-requirements != ''" }.each { |name, condition| fail!("#{name} must run whenever the caller asked for it") unless step(name)["if"] == condition }
fail!("the gate itself must have no condition") if step("Gate").key?("if")
fail!("a check is shown by the task that the caller names, or by its target") unless INPUTS.dig("task", "default") == "" && JOB["name"] == "${{ inputs.task || format('Make / {0}', inputs.target) }} on ${{ matrix.os }}"

def run_step(name, env, tools)
  Dir.mktmpdir("conform-") do |dir|
    calls = File.join(dir, "calls")
    File.write(calls, "")
    tools.each do |tool, body|
      File.write(File.join(dir, tool), "#!/usr/bin/env bash\nprintf '%s\\n' \"#{tool} $*\" >> #{calls}\n#{body}\n")
      File.chmod(0o755, File.join(dir, tool))
    end
    out, err, status = Open3.capture3({ "PATH" => "#{dir}:#{ENV.fetch('PATH')}" }.merge(env), "bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", step(name)["run"], chdir: dir)
    [status.success?, File.read(calls).lines.map(&:chomp), out + err]
  end
end

ok, calls, out = run_step("Install the Python requirements", { "PYTHON" => "3.13", "REQUIREMENTS" => "requirements.txt ci/more.txt" }, { "python3" => "" })
fail!("requirements: #{calls}\n#{out}") unless ok && calls == ["python3 -m pip install --require-hashes --only-binary :all: -r requirements.txt -r ci/more.txt"]
ok, calls, out = run_step("Install the Python requirements", { "PYTHON" => "", "REQUIREMENTS" => "requirements.txt" }, { "python3" => "" })
fail!("requirements without a Python must be refused by name: #{calls}\n#{out}") if ok || !calls.empty? || !out.include?("::error::python-requirements needs python")

# GitHub drops a connection now and then. A second or third attempt is made, a fourth is not.
install = ->(works_on) { run_step("Install the Ansible collections", { "REQUIREMENTS" => "a/requirements.yml" }, { "ansible-galaxy" => "[[ $(grep -c '^ansible-galaxy' \"$(dirname \"$0\")/calls\") -ge #{works_on} ]]", "sleep" => "" }) }
{ 1 => 1, 2 => 2, 3 => 3 }.each do |works_on, attempts|
  ok, calls, out = install.call(works_on)
  fail!("collections: an install that works on attempt #{works_on}: #{calls}\n#{out}") unless ok && calls.grep(/^ansible-galaxy/) == ["ansible-galaxy collection install --offline -r a/requirements.yml"] * attempts
end
ok, calls, out = install.call(4)
fail!("collections: three failures must fail the gate: #{calls}\n#{out}") if ok || calls.grep(/^ansible-galaxy/).size != 3 || !out.include?("::error::The collections could not be installed in three attempts.")

ok, calls, = run_step("Gate", { "TARGET" => "conform" }, { "make" => "" })
fail!("gate: #{calls}") unless ok && calls == ["make conform"]
ok, = run_step("Gate", { "TARGET" => "conform" }, { "make" => "exit 2" })
fail!("gate: a failing target passed") if ok

puts "conform workflow: ok"
