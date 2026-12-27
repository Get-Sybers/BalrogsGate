# The collections of BalrogsGate: one to each stage, each with the files that a caller's collection must have, named and
# imported by the same rules, and each with its needs declared.
require "fileutils"
require "open3"
require "tmpdir"
require "yaml"

ROOT = File.expand_path("..", __dir__)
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

# One entry of a manifest installs them all, from GitHub at a tag, and from then on a playbook knows them by their names.
Dir.mktmpdir("import-") do |dir|
  hub = File.join(dir, "hub")
  FileUtils.mkdir_p(File.join(hub, File.dirname(PLACE)))
  FileUtils.cp_r(path, File.join(hub, PLACE))
  FileUtils.rm_rf(Dir[File.join(hub, PLACE, "*/{.ansible,.tox}")])
  git = ["git", "-C", hub, "-c", "user.name=t", "-c", "user.email=t@example.invalid", "-c", "commit.gpgsign=false", "-c", "tag.gpgsign=false"]
  [["init", "-q"], ["add", "-A"], ["commit", "-q", "-m", "x"], ["tag", "v1.2.3"]].each { |step| system(*git, *step, exception: true) }
  manifest = File.read(File.join(ROOT, "templates/ci-deployment/requirements.yml"))
  fail!("the manifest of a caller has one entry") unless YAML.safe_load(manifest)["collections"].map { |entry| entry["name"] } == ["git+https://github.com/Get-Sybers/BalrogsGate.git#/#{PLACE}/"]
  File.write(File.join(dir, "requirements.yml"), manifest.sub("https://github.com/Get-Sybers/BalrogsGate.git", "file://#{hub}").gsub("REPLACE_WITH_BALROGSGATE_VERSION", "v1.2.3"))
  plays = STAGES.flat_map { |stage| Dir[path(stage, "playbooks/*.yml")].map { |file| "get_sybers.#{stage}.#{File.basename(file, '.yml')}" } }
  File.write(File.join(dir, "site.yml"), "---\n" + plays.map { |play| "- name: Import #{play}\n  ansible.builtin.import_playbook: #{play}\n" }.join)
  File.write(File.join(dir, "ansible.cfg"), "")
  env = { "LANG" => "C.UTF-8", "ANSIBLE_HOME" => File.join(dir, "home"), "ANSIBLE_COLLECTIONS_PATH" => File.join(dir, "installed"), "ANSIBLE_CONFIG" => File.join(dir, "ansible.cfg") }
  out, status = Open3.capture2e(env, "ansible-galaxy", "collection", "install", "--offline", "-r", "requirements.yml", "-p", "installed", chdir: dir)
  fail!("the collections are not installed: #{out}") unless status.success?
  installed = Dir[File.join(dir, "installed", PLACE, "*")].map { |folder| File.basename(folder) }.sort
  fail!("one entry installs #{installed}") unless installed == STAGES
  STAGES.each do |stage|
    more = Dir.children(File.join(dir, "installed", PLACE, stage)) - %w[CHANGELOG.md FILES.json LICENSE MANIFEST.json Makefile README.md changelogs extensions inventory meta playbooks requirements.txt requirements.yml roles]
    fail!("#{stage}: what checks the collection is no part of it: #{more}") unless more.empty?
  end
  out, status = Open3.capture2e(env, "ansible-playbook", "-i", "localhost,", "--list-tasks", "site.yml", chdir: dir)
  fail!("a playbook does not import the plays by their names: #{out}") unless status.success? && plays.size == 7
end
puts "collections: ok"
