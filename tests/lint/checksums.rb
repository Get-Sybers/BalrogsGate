# Whatever pip installs has a checksum, in the lists that BalrogsGate writes as in those that a caller hands it, and pip is told
# to take nothing without one. Nothing is built on the way either: a build fetches more, and nobody checks that.
require "yaml"

ROOT = File.expand_path("../..", __dir__)
def fail!(message) = raise(message)
tracked = Dir.chdir(ROOT) { IO.popen(%w[git ls-files], &:read) }.lines(chomp: true)

# Every list, but for those that a test means to be refused.
lists = tracked.grep(%r{requirements\.txt\z|/files/[\d.]+(?:-sanity)?\.txt\z}).grep_v(%r{/testdata/})
fail!("the lists are #{lists}") unless lists.size == 18
ENTRY = /\A[a-z0-9-]+==\S+(?: +;[^#]+?)?(?:\s+--hash=sha256:\h{64})+\s*\z/
def loose(text) = text.gsub("\\\n", " ").lines(chomp: true).reject { |line| line.empty? || line.match?(/\A\s*#/) || line.match?(/\A--only-binary :all:\z/) || line.match?(ENTRY) }
lists.each { |path| loose(File.read(File.join(ROOT, path))).then { |lines| fail!("#{path}: no exact version, or no checksum: #{lines.first(2)}") unless lines.empty? } }
# Who raises each: Dependabot, or the script that writes it.
watched = YAML.safe_load_file(File.join(ROOT, ".github/dependabot.yml"))["updates"].group_by { |entry| entry["package-ecosystem"] }.transform_values { |entries| entries.flat_map { |entry| entry["directories"] || [entry["directory"]] } }
raised = watched.values_at("pip", "uv").flatten
# Below .github/ GitHub lets it change workflow files alone: any other pin there would stay as it is.
stuck = watched.except("github-actions").values.flatten.select { |folder| folder.start_with?("/.github") }
fail!("Dependabot may not raise what is in #{stuck}") unless stuck.empty?
written = tracked.grep(%r{/pre_commit_environments/files/})
fail!("nobody raises #{lists.reject { |path| raised.include?("/#{File.dirname(path)}") || written.include?(path) }}") unless lists.all? { |path| raised.include?("/#{File.dirname(path)}") || written.include?(path) }
update = YAML.safe_load_file(File.join(ROOT, ".github/workflows/update.yml"))["jobs"]["update"]["with"]
fail!("the weekly update does not write #{written - update['files'].split}") unless (written - update["files"].split).empty? && update["command"].include?("ruby .github/scripts/environments.rb")
# A list that is compiled has every pin of the short one.
tracked.grep(/requirements\.in\z/).each do |path|
  whole = File.read(File.join(ROOT, path.sub(/in\z/, "txt")))
  short = File.read(File.join(ROOT, path)).scan(/^([\w.-]+)==(\S+)/)
  behind = short.reject { |name, version| whole.match?(/^#{Regexp.escape(name.downcase.tr('_', '-'))}==#{Regexp.escape(version)}[ ;]/) }
  fail!("#{path.sub(/in\z/, 'txt')} is behind its source: #{behind}. The command at its top compiles it again") unless behind.empty? && !short.empty?
end

def unchecked(run) = run.gsub("\\\n", " ").lines.grep(/\bpip3?"? (?:install|download)\b/).grep_v(/--require-hashes/).map(&:strip)
flows = Dir[File.join(ROOT, ".github/workflows/*.yml"), File.join(ROOT, "templates/*.yml")].to_h { |file| [File.basename(file), YAML.safe_load_file(file)] }
flows.each do |file, flow|
  lines = flow["jobs"].values.flat_map { |job| [job.dig("with", "command"), *(job["steps"] || []).map { |step| step["run"] }] }.flat_map { |run| unchecked(run.to_s) }
  fail!("#{file}: pip takes a package without its checksum: #{lines}") unless lines.empty?
end

# The rules themselves.
fail!("a good list is refused") unless loose("# x\na==1 ; python_version < '4' \\\n    --hash=sha256:#{'a' * 64} \\\n    --hash=sha256:#{'b' * 64}\n    # via b\n").empty?
["a==1\n", "a>=1 --hash=sha256:#{'a' * 64}\n", "a==1 --hash=md5:#{'a' * 32}\n", "-r other.txt\n"].each { |text| fail!("#{text.inspect} passed") if loose(text).empty? }
{ "pip install -r x" => 1, "\"$V/bin/pip\" install --quiet \\\n  -r x" => 1, "python3 -m pip install a" => 1, "pip install --require-hashes -r x" => 0, "\"$V/bin/pip\" install --quiet --require-hashes \\\n  -r x" => 0 }.each do |run, wanted|
  fail!("#{run.inspect}: #{unchecked(run)}") unless unchecked(run).size == wanted
end
puts "checksums: ok"
