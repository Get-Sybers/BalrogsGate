# One entry of a caller's manifest installs the four collections, and from then on a playbook knows their plays by name.
require "fileutils"
require "open3"
require "tmpdir"
require "yaml"

ROOT = File.expand_path("../..", __dir__)
PLACE = "ansible_collections/get_sybers"
STAGES = %w[merge pre_commit pull_request release].freeze
def fail!(message) = raise(message)
def path(*parts) = File.join(ROOT, PLACE, *parts)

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
  fail!("a playbook does not import the plays by their names: #{out}") unless status.success? && plays.size == 10
end
puts "collections install: ok"
