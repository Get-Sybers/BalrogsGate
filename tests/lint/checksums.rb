# What BalrogsGate installs with pip comes with its checksum, and pip is told to take nothing without one. A list that a caller
# writes is the caller's: there the pins count, and the checksums if it has them.
require "yaml"

ROOT = File.expand_path("../..", __dir__)
def fail!(message) = raise(message)
tracked = Dir.chdir(ROOT) { IO.popen(%w[git ls-files], &:read) }.lines(chomp: true)

# The lists that an Ansible controller of ours is installed from.
lists = tracked.grep(%r{\A(?:ansible_collections/get_sybers/\w+|templates/ci-deployment|\.github/bake-template)/requirements\.txt\z})
fail!("the lists are #{lists}") unless lists.size == 6
def loose(text) = text.gsub("\\\n", " ").lines(chomp: true).reject { |line| line.empty? || line.match?(/\A[a-z0-9-]+==\S+(?:\s+--hash=sha256:\h{64})+\s*\z/) }
lists.each { |path| loose(File.read(File.join(ROOT, path))).then { |lines| fail!("#{path}: no exact version, or no checksum: #{lines.first(2)}") unless lines.empty? } }
Dependabot = YAML.safe_load_file(File.join(ROOT, ".github/dependabot.yml"))["updates"].select { |entry| entry["package-ecosystem"] == "pip" }.flat_map { |entry| entry["directories"] || [entry["directory"]] }
fail!("Dependabot does not raise #{lists.map { |path| "/#{File.dirname(path)}" } - Dependabot}") unless (lists.map { |path| "/#{File.dirname(path)}" } - Dependabot).empty?

# These install what the caller has listed.
CALLERS = { "reusable-ansible.yml" => 2, "reusable-conform.yml" => 1, "reusable-gate-build.yml" => 1, "reusable-gate-unit.yml" => 1, "reusable-gate-integration.yml" => 1 }.freeze
def unchecked(run) = run.gsub("\\\n", " ").lines.grep(/\bpip3?"? install\b/).grep_v(/--require-hashes/).map(&:strip)
flows = Dir[File.join(ROOT, ".github/workflows/*.yml"), File.join(ROOT, "templates/*.yml")].to_h { |file| [File.basename(file), YAML.safe_load_file(file)] }
found = flows.transform_values { |flow| flow["jobs"].values.flat_map { |job| job["steps"] || [] }.flat_map { |step| unchecked(step["run"].to_s) } }.reject { |_, lines| lines.empty? }
found.each { |file, lines| fail!("#{file}: pip takes a package without its checksum: #{lines}") unless lines.size == CALLERS[file] && lines.all? { |line| line.match?(/"\$REQUIREMENTS"|"\$\{arguments\[@\]\}"/) } }
fail!("an exception that is not needed any more: #{CALLERS.keys - found.keys}") unless (CALLERS.keys - found.keys).empty?

# The rules themselves.
fail!("a good list is refused") unless loose("a==1 \\\n    --hash=sha256:#{'a' * 64} \\\n    --hash=sha256:#{'b' * 64}\n").empty?
["a==1\n", "a>=1 --hash=sha256:#{'a' * 64}\n", "a==1 --hash=md5:#{'a' * 32}\n"].each { |text| fail!("#{text.inspect} passed") if loose(text).empty? }
{ "pip install -r x" => 1, "\"$V/bin/pip\" install --quiet \\\n  -r x" => 1, "python3 -m pip install a" => 1, "pip install --require-hashes -r x" => 0, "\"$V/bin/pip\" install --quiet --require-hashes \\\n  -r x" => 0 }.each do |run, wanted|
  fail!("#{run.inspect}: #{unchecked(run)}") unless unchecked(run).size == wanted
end
puts "checksums: ok"
