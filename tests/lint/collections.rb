# The collections of BalrogsGate: Pre-commit, Pull request, Merge and Release, each with the files that a caller's collection must
# have, named by the same rules, and each with its needs declared. tests/integration/collections-install.rb installs them.
require "yaml"

ROOT = File.expand_path("../..", __dir__)
PLACE = "ansible_collections/get_sybers"
STAGES = %w[merge pre_commit pull_request release].freeze
def fail!(message) = raise(message)
def path(*parts) = File.join(ROOT, PLACE, *parts)
def load(*parts) = YAML.safe_load_file(path(*parts))

there = Dir[path("*")].map { |dir| File.basename(dir) }.sort
fail!("the collections: #{there}") unless there == STAGES
MUST_HAVE = YAML.safe_load_file(File.join(ROOT, "templates/ci-ansible.yml")).dig("jobs", "lint", "with", "must-have").split + %w[README.md CHANGELOG.md LICENSE]
STAGES.each do |stage|
  lacks = MUST_HAVE.reject { |file| File.exist?(path(stage, file)) }
  fail!("BalrogsGate asks every collection for these, and #{stage} lacks them: #{lacks}") unless lacks.empty?
  galaxy = load(stage, "galaxy.yml")
  fail!("#{stage}: its folder, its name and its licence agree") unless galaxy.slice("namespace", "name", "license") == { "namespace" => "get_sybers", "name" => stage, "license" => ["MIT"] }
  roles = Dir[path(stage, "roles/*")].map { |dir| File.basename(dir) }
  odd = roles.reject { |role| role.start_with?("#{stage}_") }
  fail!("#{stage}: a role has the name of its collection in front: #{odd}") unless odd.empty?
  roles.each { |role| fail!("#{stage}: #{role} has another name or licence in its meta") unless load(stage, "roles", role, "meta/main.yml")["galaxy_info"].slice("role_name", "license") == { "role_name" => role, "license" => "MIT" } }
  # What it takes from another collection it says so, and nothing else.
  used = Dir[path(stage, "{playbooks,roles,extensions}/**/*.yml")].select { |file| File.file?(file) }.flat_map { |file| File.read(file).scan(/\bget_sybers\.([a-z_]+)\./).flatten }.uniq - [stage]
  fail!("#{stage} uses #{used}, and declares #{galaxy['dependencies'].keys}") unless used.sort.map { |name| "get_sybers.#{name}" } == galaxy["dependencies"].keys.sort
end
versions = STAGES.map { |stage| load(stage, "galaxy.yml")["version"] }.uniq
fail!("they are released together, at one version: #{versions}") unless versions.size == 1

# What they have in common is the same, and .github/scripts/collections.sh is what copies it.
common = File.read(File.join(ROOT, ".github/scripts/collections.sh"))[/^common=\((.*?)^\)/m, 1].split
common.product(STAGES).each { |file, stage| fail!("#{stage}/#{file} differs: run .github/scripts/collections.sh") unless File.read(path(stage, file)) == File.read(path("pre_commit", file)) }
puts "collections: ok"
