require "yaml"

root = File.expand_path("..", __dir__)
workflow = YAML.safe_load_file(File.join(root, ".github/workflows/reusable-ansible.yml"))
jobs = workflow.fetch("jobs")
collection = jobs.fetch("collection")

{
  "sanity" => "sanity",
  "unit" => "unit",
  "integration" => "integration"
}.each do |job_name, scope|
  step_id = "#{scope}-matrix"
  output = collection.fetch("outputs").fetch("#{scope}-envs")
  raise "#{scope}: output must come from its tox matrix step" unless output == "${{ steps.#{step_id}.outputs.envlist }}"

  step = collection.fetch("steps").find { |item| item["id"] == step_id }
  raise "#{scope}: missing tox-ansible matrix generation step" unless step
  raise "#{scope}: matrix must use caller tox configuration" unless step["run"].include?("--conf tox-ansible.ini --gh-matrix --matrix-scope #{scope}")

  job = jobs.fetch(job_name)
  raise "#{job_name}: must run every generated tox environment" unless
    job.dig("strategy", "matrix", "env") == "${{ fromJSON(needs.collection.outputs.#{scope}-envs) }}"
  python = job.fetch("steps").find { |item| item["uses"].to_s.start_with?("actions/setup-python@") }
  versions = python.fetch("with").fetch("python-version").lines.map(&:strip)
  raise "#{job_name}: install matrix Python before activating toolchain Python" unless
    versions == ['${{ matrix.env.python }}', '${{ inputs.python }}']
  raise "#{job_name}: must execute the matrix environment" unless
    job.fetch("steps").any? { |item| item["run"] == 'tox --ansible -e "$TOX_ENV" --conf tox-ansible.ini' }
end

raise "unit: must wait for collection and sanity" unless jobs.fetch("unit").fetch("needs").sort == %w[collection sanity]
raise "integration: must wait for collection and unit" unless jobs.fetch("integration").fetch("needs").sort == %w[collection unit]
raise "integration: empty configured matrices must be skipped" unless jobs.dig("integration", "if").to_s.include?("contains(needs.collection.outputs.integration-envs")

install = collection.fetch("steps").find { |step| step["name"] == "Install toolchain" }
script = install.fetch("run")
raise "ansible-lint must come from the caller pre-commit pin" unless
  script.include?('select(.repo == "https://github.com/ansible/ansible-lint")') &&
  script.include?('ansible-lint==${rev#v}') &&
  script.include?("must pin ansible-lint")
raise "ansible-lint version must not be a workflow input" if (workflow["on"] || workflow[true]).dig("workflow_call", "inputs")&.key?("ansible-lint")

puts "ansible workflow: ok"
