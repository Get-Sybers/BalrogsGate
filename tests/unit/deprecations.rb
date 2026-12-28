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

# One hold, in every list that BalrogsGate writes, in what they are compiled from, in Dependabot and in the hook.
below = read(".github/scripts/environments.rb")[/"cryptography<(\d+)"/, 1].to_i
fail!("the lists of the environments have no hold") if below.zero?
pins = tracked.grep(%r{(?:requirements|files/[\d.]+)\.txt\z}).to_h { |path| [path, read(path)[/^cryptography==(\d+)/, 1]] }.compact
fail!("no file pins cryptography") if pins.empty?
pins.each { |path, major| fail!("#{path}: cryptography #{major} is not below #{below}") unless major.to_i < below }
tracked.grep(%r{(?:\A|/)test-requirements\.in\z}).each { |path| fail!("#{path}: cryptography is not held below #{below}") unless read(path).include?("\ncryptography<#{below}\n") }
pip = YAML.safe_load(read(".github/dependabot.yml"))["updates"].select { |entry| %w[pip uv].include?(entry["package-ecosystem"]) && entry["directories"].to_s + entry["directory"].to_s !~ %r{/\.github/scripts} }
held = pip.map { |entry| entry["ignore"].to_a.find { |ignored| ignored["dependency-name"] == "cryptography" }&.fetch("versions") }
fail!("Dependabot would raise cryptography to #{below}: #{held}") unless held.any? && held.all?([">=#{below}"])

hook = YAML.safe_load(read(".github/.pre-commit-config.yaml"))["repos"].flat_map { |repo| repo["hooks"] }.find { |entry| entry["id"] == "ansible-lint" }
fail!("the hook ansible-lint has an environment of its own, and does not hold cryptography below #{below}") unless Array(hook["additional_dependencies"]).include?("cryptography<#{below}")

# The pinned Ansible itself: it warns of nothing, and the reason for the hold is still there.
playbook = ENV.fetch("PATH").split(":").map { |dir| File.join(dir, "ansible-playbook") }.find { |file| File.executable?(file) } or fail!("ansible-playbook is not here")
python = File.open(playbook, &:readline)[/\A#!(\S+)/, 1]
agent = "ansible._internal._ssh._ssh_agent"
out, status = Open3.capture2e(python, "-W", "error", "-c", "import ansible.plugins.connection.ssh, ansible.parsing.vault, #{agent} as a; print(a.__file__)")
fail!("the pinned Ansible warns: #{out}") unless status.success?
fail!("ansible-core leaves DSA out: take the hold on cryptography away, here and in #{[*workflows, VARS, '.github/dependabot.yml'].join(', ')}") unless File.read(out.lines.last.chomp).include?("DSAPublicKey")
puts "deprecations: ok"
