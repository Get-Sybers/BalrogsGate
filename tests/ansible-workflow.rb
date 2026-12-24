require "json"
require "open3"
require "tmpdir"
require "yaml"

root = File.expand_path("..", __dir__)
workflow = YAML.safe_load_file(File.join(root, ".github/workflows/reusable-ansible.yml"))
jobs = workflow.fetch("jobs")
collection = jobs.fetch("collection")
shape = collection.fetch("steps").find { |item| item["id"] == "matrices" } or raise "collection: missing the step that shapes the matrices"

{
  "sanity" => "sanity",
  "unit" => "unit",
  "integration" => "integration"
}.each do |job_name, scope|
  step_id = "#{scope}-matrix"
  output = collection.fetch("outputs").fetch("#{scope}-envs")
  raise "#{scope}: output must come from the shaped tox matrix" unless output == "${{ steps.matrices.outputs.#{scope} }}"

  step = collection.fetch("steps").find { |item| item["id"] == step_id }
  raise "#{scope}: missing tox-ansible matrix generation step" unless step
  raise "#{scope}: matrix must use caller tox configuration" unless step["run"].include?("--conf tox-ansible.ini --gh-matrix --matrix-scope #{scope}")
  raise "#{scope}: the shaping step must read the tox matrix" unless shape.dig("env", scope.upcase) == "${{ steps.#{step_id}.outputs.envlist }}"

  job = jobs.fetch(job_name)
  raise "#{job_name}: must run every generated tox environment" unless
    job.dig("strategy", "matrix") == { "include" => "${{ fromJSON(needs.collection.outputs.#{scope}-envs) }}" }
  python = job.fetch("steps").find { |item| item["uses"].to_s.start_with?("actions/setup-python@") }
  versions = python.fetch("with").fetch("python-version").lines.map(&:strip)
  raise "#{job_name}: install matrix Python before activating toolchain Python" unless
    versions == ['${{ matrix.python }}', '${{ inputs.python }}']
  run = job.fetch("steps").find { |item| item["run"] == 'tox --ansible -e "$TOX_ENV" --conf tox-ansible.ini' }
  raise "#{job_name}: must execute the matrix environment" unless run && run.dig("env", "TOX_ENV") == "${{ matrix.env }}"
end

raise "unit: must wait for collection and sanity" unless jobs.fetch("unit").fetch("needs").sort == %w[collection sanity]
raise "integration: must wait for collection and unit" unless jobs.fetch("integration").fetch("needs").sort == %w[collection unit]
# Integration is skipped only when the caller switched it off: an empty matrix fails in `collection`.
raise "integration: only the caller's input may skip it" unless jobs.dig("integration", "if") == "inputs.integration"
raise "collection: the shaping step must know whether integration was asked for" unless shape.dig("env", "WANT_INTEGRATION") == "${{ inputs.integration }}"

# The matrices as tox-ansible writes them, shaped into one name and one Python to an entry.
def tox(*names) = JSON.generate(names.map { |name| { "description" => name, "factors" => name.split("-"), "name" => name, "python" => name[/py(\d\.\d+)/, 1] } })

def matrices(script, sanity:, unit:, integration: "", want: "false")
  Dir.mktmpdir("ansible-matrices-") do |dir|
    output = File.join(dir, "output")
    env = { "SANITY" => sanity, "UNIT" => unit, "INTEGRATION" => integration, "WANT_INTEGRATION" => want, "GITHUB_OUTPUT" => output }
    out, err, status = Open3.capture3(env, "bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", script)
    written = File.exist?(output) ? File.read(output).lines.to_h { |line| line.chomp.split("=", 2) } : {}
    [status.success?, written.transform_values { |value| JSON.parse(value) }, out + err]
  end
end

script = shape.fetch("run")
sanity = tox("sanity-py3.13-2.21", "sanity-py3.12-2.19")
unit = tox("unit-py3.13-2.21")
ok, written, out = matrices(script, sanity: sanity, unit: unit)
raise "the matrices were not shaped:\n#{out}" unless ok && written == {
  "sanity" => [{ "env" => "sanity-py3.13-2.21", "python" => "3.13" }, { "env" => "sanity-py3.12-2.19", "python" => "3.12" }],
  "unit" => [{ "env" => "unit-py3.13-2.21", "python" => "3.13" }], "integration" => []
}
ok, written, out = matrices(script, sanity: sanity, unit: unit, integration: tox("integration-py3.13-2.21"), want: "true")
raise "the integration matrix was not shaped:\n#{out}" unless ok && written["integration"] == [{ "env" => "integration-py3.13-2.21", "python" => "3.13" }]
# Asked for and not there: a failure, never a skipped job.
["[]", ""].each do |empty|
  ok, written, out = matrices(script, sanity: sanity, unit: unit, integration: empty, want: "true")
  raise "integration was asked for, found nothing and passed" if ok || !written.empty?
  raise "the missing integration tests must be named:\n#{out}" unless
    out.include?("::error::tox-ansible found no integration environment. integration is on: add tests under tests/integration, or call with integration: false.")
end
{ "sanity" => { sanity: "[]", unit: unit }, "unit" => { sanity: sanity, unit: "" } }.each do |scope, given|
  ok, written, out = matrices(script, **given)
  raise "an empty #{scope} matrix passed" if ok || !written.empty?
  raise "the empty #{scope} matrix must be named:\n#{out}" unless out.include?("::error::tox-ansible found no #{scope} environment.")
end
ok, = matrices(script, sanity: JSON.generate([{ "name" => "sanity", "python" => 3.13 }]), unit: unit)
raise "a matrix entry without a name and a Python as text passed" if ok

install = collection.fetch("steps").find { |step| step["name"] == "Install toolchain" }
script = install.fetch("run")
raise "ansible-lint must come from the caller pre-commit pin" unless
  script.include?('select(.repo == "https://github.com/ansible/ansible-lint")') &&
  script.include?('ansible-lint==${rev#v}') &&
  script.include?("must pin ansible-lint")
raise "ansible-lint version must not be a workflow input" if (workflow["on"] || workflow[true]).dig("workflow_call", "inputs")&.key?("ansible-lint")

puts "ansible workflow: ok"
