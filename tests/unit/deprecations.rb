# No deprecation is hidden, and what BalrogsGate installs warns of none. ansible-core imports DSA, which cryptography
# deprecates from version 51 on, so cryptography is held below it. The hold goes when ansible-core leaves DSA out.
require "open3"
require "tmpdir"
require "yaml"

ROOT = File.expand_path("../..", __dir__)
def fail!(message) = raise(message)
def read(path) = File.read(File.join(ROOT, path), encoding: "UTF-8")
tracked = Dir.chdir(ROOT) { IO.popen(%w[git ls-files], &:read) }.lines(chomp: true).select { |path| File.file?(File.join(ROOT, path)) }

HIDDEN = /PYTHONWARNINGS|DEPRECATION_WARNINGS|^\s*deprecation_warnings\s*=|(?:python3?|pytest)\b[^\n]* -W ?(?:ignore|i\b)|filterwarnings\s*=/
tracked.grep(/\.(?:ya?ml|sh|cfg|ini|toml|j2)\z|Makefile\z/).each do |path|
  line = read(path).lines.index { |text| text.match?(HIDDEN) }
  fail!("#{path}:#{line + 1}: a deprecation warning is hidden: #{read(path).lines[line].strip}") if line
end

# One hold, wherever Ansible is installed: the workflows, the lint role, the pins and Dependabot.
VARS = "ansible_collections/get_sybers/pre_commit/roles/pre_commit_ansible/vars/main.yml"
below = YAML.safe_load(read(VARS)).fetch("pre_commit_ansible_cryptography_below")
workflows = tracked.grep(%r{\A\.github/workflows/}).select { |path| read(path).match?(/pip install[^\n]*ansible-core==/) }
fail!("no workflow installs ansible-core any more") if workflows.empty?
workflows.each do |path|
  fail!("#{path}: cryptography is not held below #{below}") unless YAML.safe_load(read(path)).dig("env", "CRYPTOGRAPHY_BELOW") == below.to_s
end
pins = tracked.grep(/requirements\.txt\z/).to_h { |path| [path, read(path)[/^cryptography==(\d+)/, 1]] }.compact
fail!("no file pins cryptography") if pins.empty?
pins.each { |path, major| fail!("#{path}: cryptography #{major} is not below #{below}") unless major.to_i < below }
pip = YAML.safe_load(read(".github/dependabot.yml"))["updates"].select { |entry| entry["package-ecosystem"] == "pip" }
held = pip.map { |entry| entry["ignore"].to_a.find { |ignored| ignored["dependency-name"] == "cryptography" }&.fetch("versions") }
fail!("Dependabot would raise cryptography to #{below}: #{held}") unless held.any? && held.all?([">=#{below}"])

hook = YAML.safe_load(read(".github/.pre-commit-config.yaml"))["repos"].flat_map { |repo| repo["hooks"] }.find { |entry| entry["id"] == "ansible-lint" }
fail!("the hook ansible-lint has an environment of its own, and does not hold cryptography below #{below}") unless Array(hook["additional_dependencies"]).include?("cryptography<#{below}")

# Every job that installs the toolchain of a collection does so under the hold, and a caller's own pin stands.
jobs = %w[reusable-ansible.yml reusable-gate-build.yml reusable-gate-unit.yml reusable-gate-integration.yml].flat_map { |file| YAML.safe_load(read(".github/workflows/#{file}"))["jobs"].values }
steps = jobs.flat_map { |job| job["steps"] || [] }.select { |step| step["run"].to_s.match?(/pip install -r/) }
fail!("a toolchain is installed in #{steps.size} jobs, and not in 5") unless steps.size == 5
steps.each do |step|
  { "tox==1\n" => "cryptography<51\n", "cryptography-vectors==1\n" => "cryptography<51\n", "cryptography==51.0.1\n" => nil, "Cryptography >= 50\n" => nil }.each do |pinned, wanted|
    Dir.mktmpdir("hold-") do |dir|
      File.write(File.join(dir, "pins.txt"), pinned)
      File.write(File.join(dir, ".pre-commit-config.yaml"), "repos:\n  - repo: https://github.com/ansible/ansible-lint\n    rev: v26.11.1\n")
      File.write(File.join(dir, "python3"), "#!/usr/bin/env bash\necho \"$PIP_CONSTRAINT\" > told\n")
      File.chmod(0o755, File.join(dir, "python3"))
      env = { "PATH" => "#{dir}:#{ENV.fetch('PATH')}", "REQUIREMENTS" => "pins.txt", "CORE" => "", "CRYPTOGRAPHY_BELOW" => "51", "RUNNER_TEMP" => dir, "GITHUB_ENV" => File.join(dir, "env"), "PIP_CONSTRAINT" => nil }
      out, status = Open3.capture2e(env, "bash", "-eo", "pipefail", "-c", step["run"], chdir: dir)
      fail!("the hold: #{out}") unless status.success?
      file = File.join(dir, "constraints.txt")
      now = File.read(File.join(dir, "told")).chomp
      later = File.exist?(File.join(dir, "env")) ? File.read(File.join(dir, "env")) : ""
      good = wanted ? File.read(file) == wanted && now == file && later == "PIP_CONSTRAINT=#{file}\n" : !File.exist?(file) && now.empty? && later.empty?
      fail!("the hold with #{pinned.inspect}: #{now.inspect}, #{later.inspect}") unless good
    end
  end
end

# The pinned Ansible itself: it warns of nothing, and the reason for the hold is still there.
playbook = ENV.fetch("PATH").split(":").map { |dir| File.join(dir, "ansible-playbook") }.find { |file| File.executable?(file) } or fail!("ansible-playbook is not here")
python = File.open(playbook, &:readline)[/\A#!(\S+)/, 1]
agent = "ansible._internal._ssh._ssh_agent"
out, status = Open3.capture2e(python, "-W", "error", "-c", "import ansible.plugins.connection.ssh, ansible.parsing.vault, #{agent} as a; print(a.__file__)")
fail!("the pinned Ansible warns: #{out}") unless status.success?
fail!("ansible-core leaves DSA out: take the hold on cryptography away, here and in #{[*workflows, VARS, '.github/dependabot.yml'].join(', ')}") unless File.read(out.lines.last.chomp).include?("DSAPublicKey")
puts "deprecations: ok"
