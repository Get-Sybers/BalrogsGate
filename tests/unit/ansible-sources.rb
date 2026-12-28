# Every repository's Ansible comes from GitHub: the lint tier refuses a list that names Ansible Galaxy and a command
# that may ask it, and no job of the Ansible gate can reach it.
require "fileutils"
require "open3"
require "tmpdir"
require "yaml"

ROOT = File.expand_path("../..", __dir__)
def fail!(message) = raise(message)
def load(name) = YAML.safe_load_file(File.join(ROOT, ".github/workflows/reusable-#{name}.yml")).fetch("jobs")

hooks = load("lint").fetch("hooks")
step = hooks["steps"].find { |item| item["name"].start_with?("Ansible takes") }
fail!("nothing may switch the rule off") if hooks["if"] || step["if"]

# The rule in a fresh repository; returns [passed, findings].
RULE = step.fetch("run")
def judge(files)
  Dir.mktmpdir("ansible-sources-") do |repo|
    files.each do |path, body|
      FileUtils.mkdir_p(File.join(repo, File.dirname(path)))
      File.write(File.join(repo, path), body)
    end
    system("git", "init", "-q", repo, exception: true)
    system("git", "-C", repo, "add", "-A", exception: true)
    out, err, status = Open3.capture3("bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", RULE, chdir: repo)
    fail!("the rule itself complains: #{err}") unless err.empty? || err.include?("bad file")
    [status.success?, out.lines.map(&:chomp)]
  end
end

SHA = "0d9e2e4b2f2eb3014f84fffffb92a9641f2a9767"
def list(name, version, type: "git") = "collections:\n  - name: #{name}\n#{"    type: #{type}\n" if type}    version: #{version}\n"
POSIX = "https://github.com/ansible-collections/ansible.posix.git"

# What may stand in a list.
{ "a commit" => list(POSIX, SHA), "a commit with its release" => list(POSIX, "#{SHA} # 2.2.2"),
  "a release of BalrogsGate" => list("git+https://github.com/Get-Sybers/BalrogsGate.git#/ansible_collections/get_sybers/", "v0.10.0"), "a commit of a SHA-256 repository" => list(POSIX, "a" * 64),
  "a collection in a directory" => list("git+https://github.com/Get-Sybers/GoDFIR-toolz.git#/ansible_collections/get_sybers/godfir_run/", SHA),
  "a template's placeholder" => list("https://github.com/Get-Sybers/BalrogsGate.git", "REPLACE_WITH_BALROGSGATE_VERSION"),
  "a role" => "roles:\n  - name: docker\n    src: git+https://github.com/geerlingguy/ansible-role-docker.git\n    version: #{SHA}\n",
  "the old form" => "- src: https://github.com/geerlingguy/ansible-role-docker\n  version: #{SHA}\n",
  "an empty list" => "collections: []\nroles:\n", "a comment alone" => "# nothing yet\n",
  "a list that is not Ansible's" => "dependencies:\n  - name: redis\n    version: 1.x\n" }.each do |what, body|
  ok, found = judge("a/requirements.yml" => body)
  fail!("#{what} was refused: #{found}") unless ok && found.empty?
end

# What may not, with the line it stands on.
{ "a Galaxy name" => [list("ansible.posix", '"2.2.2"', type: nil), 2, "ansible.posix does not come from GitHub. Name its repository: name: https://github.com/<owner>/<repository>.git, type: git"],
  "a name alone" => ["collections:\n  - ansible.posix\n", 2, "ansible.posix does not come from GitHub"],
  "an entry without a name" => ["collections:\n  - source: https://galaxy.ansible.com\n", 2, "An entry without a name"],
  "a repository taken for a tarball" => [list(POSIX, '"2.2.2"', type: nil), 2, "type: git"],
  "another host" => [list("https://gitlab.com/a/b.git", SHA), 2, "does not come from GitHub"],
  "a host that only begins like GitHub" => [list("https://github.com.example.org/a/b.git", SHA), 2, "does not come from GitHub"],
  "a release" => [list(POSIX, '"2.2.2"'), 2, "is at 2.2.2, which can be moved. Pin it to the full commit"], "a release with a v" => [list(POSIX, "v2.2.2"), 2, "is at v2.2.2"],
  "a release of what is called like BalrogsGate" => [list("https://github.com/Get-Sybers/BalrogsGate2.git", "v0.10.0"), 2, "is at v0.10.0"], "a branch of BalrogsGate" => [list("https://github.com/Get-Sybers/BalrogsGate.git", "main"), 2, "is at main"],
  "a branch" => [list(POSIX, "main"), 2, "is at main, which can be moved. Pin it"], "a range" => [list(POSIX, '">=2.2.0,<3.0.0"'), 2, "is at >=2.2.0,<3.0.0"],
  "a short commit" => [list(POSIX, "0d9e2e4"), 2, "is at 0d9e2e4"], "a branch with a version" => [list(POSIX, "stable-2.16"), 2, "is at stable-2.16"],
  "no version" => ["collections:\n  - name: #{POSIX}\n    type: git\n", 2, "is at no version"],
  "a Galaxy role" => ["collections: []\nroles:\n  - geerlingguy.docker\n", 3, "geerlingguy.docker does not come from GitHub. Name its repository: src: https://github.com/<owner>/<repository>, version"],
  "a role of the old form" => ["- src: geerlingguy.docker\n  version: 7.4.1\n", 1, "does not come from GitHub"],
  "a role's tarball" => ["roles:\n  - src: https://github.com/a/b/archive/1.2.3.tar.gz\n    version: 1.2.3\n", 2, "does not come from GitHub"],
  "a list that is broken" => ["collections: [\n", 1, "yq cannot read this list"] }.each do |what, (body, line, message)|
  ok, found = judge("a/requirements.yml" => body)
  fail!("#{what}: #{found}") if ok || found.size != 1 || !found.first.start_with?("::error file=a/requirements.yml,line=#{line}::") || !found.first.include?(message)
end
# A collection of the same repository is taken from its folder, which is in the commit. Any other folder is somebody's guess.
folder = ->(name) { "collections:\n  - name: #{name}\n    type: dir\n" }
sibling = { "ansible_collections/a/b/galaxy.yml" => "name: b\n" }
fail!("a collection of this repository was refused") unless judge(sibling.merge("requirements.yml" => folder.call("ansible_collections/a/b"))) == [true, []]
%w[ansible_collections/a/c ../b /etc ansible_collections/a/b/../b].each do |name|
  fail!("the folder #{name} was accepted") if judge(sibling.merge("requirements.yml" => folder.call(name))).first
end
bad = list("ansible.posix", "2.2.2", type: nil)
%w[requirements.yml requirements.yaml tests/integration/requirements.yml extensions/molecule/default/collections.yml ansible-requirements.yml].each do |path|
  fail!("#{path} is a list, too") if judge(path => bad).first
end
inside = "version: 3\ndependencies:\n  galaxy:\n    collections:\n      - name: ansible.posix\n"
fail!("an execution environment holds a list, too") if judge("deploy/execution-environment.yml" => inside).first
fail!("an execution environment may name a file") unless judge("execution-environment.yml" => "dependencies:\n  galaxy: requirements.yml\n").first

# Commands, wherever they stand. The tool's name is put in here, or this file would break its own rule.
GALAXY = "ansible-galaxy"
{ "Makefile" => "deps:\n\t#{GALAXY} collection install --offline -r requirements.yml\n",
  "setup.sh" => "\"$VENV/bin/#{GALAXY}\" collection install \\\n  -r requirements.yml \\\n  --offline || exit 1\n",
  "verify.sh" => "#{GALAXY} collection verify --offline ansible.posix\n", "roles.sh" => "#{GALAXY} role install --no-deps -r requirements.yml\n",
  "words.rb" => "run!(\"#{GALAXY}\", \"role\", \"install\", \"--no-deps\", \"-r\", list)\nrun!('#{GALAXY}', 'collection', 'install', '--offline', '-r', list)\n",
  "bake.yml" => "fail_msg: Install them (#{GALAXY} collection install -r requirements.yml -p <path>), then run again.\n",
  "other.sh" => "#{GALAXY} collection build --force; #{GALAXY} collection list\n", "note.sh" => "# #{GALAXY} collection install ansible.posix\n",
  "README.md" => "Run `#{GALAXY} collection install` first.\n\n```sh\nmake deps\n```\n\nThen `#{GALAXY} collection verify`.\n",
  "CHANGELOG.md" => "```sh\n#{GALAXY} collection install ansible.posix\n```\n" }.each do |path, body|
  ok, found = judge(path => body)
  fail!("#{path} was refused: #{found}") unless ok && found.empty?
end
{ "Makefile" => ["deps:\n\t#{GALAXY} collection install -r requirements.yml\n", 2, "write --offline"],
  "ci.yml" => ["run: |\n  build/venv/bin/#{GALAXY} collection install --no-cache -r requirements.yml -p x\n", 2, "write --offline"],
  "setup.sh" => ["echo\n\"$VENV/bin/#{GALAXY}\" collection install \\\n  -r requirements.yml \\\n  --force\n", 2, "write --offline"],
  "two.sh" => ["#{GALAXY} collection install -r a.yml; echo --offline\n", 1, "write --offline"],
  "verify.sh" => ["#{GALAXY} collection verify ansible.posix\n", 1, "'#{GALAXY} collection verify' may ask Ansible Galaxy"],
  "play.yml" => ["argv: [#{GALAXY}, collection, install, ansible.posix]\n", 1, "'#{GALAXY} collection install' may ask"],
  "words.rb" => ["run!(\"#{GALAXY}\", \"role\", \"install\", \"-r\", list)\n", 1, "write --no-deps -r <list>"],
  "role.sh" => ["#{GALAXY} role install --no-deps geerlingguy.docker\n", 1, "write --no-deps -r <list>"],
  "roles.sh" => ["#{GALAXY} role install -r requirements.yml\n", 1, "write --no-deps -r <list>"],
  "both.sh" => ["#{GALAXY} install -r requirements.yml\n", 1, "write #{GALAXY} collection install --offline, or role install"],
  "docs/how.md" => ["```sh\n#{GALAXY} collection install -r requirements.yml -p <path>\n```\n", 2, "write --offline"],
  "README.md" => ["Install it:\n\n```sh\n#{GALAXY} collection install ansible.posix\n```\n", 4, "write --offline"] }.each do |path, (body, line, message)|
  ok, found = judge(path => body)
  fail!("#{path}: #{found}") if ok || found.size != 1 || !found.first.start_with?("::error file=#{path},line=#{line}::") || !found.first.include?(message)
end
ok, found = judge("requirements.yml" => bad, "Makefile" => "deps:\n\t#{GALAXY} collection install -r requirements.yml\n")
fail!("everything is told at once: #{found}") if ok || found.size != 2

# Wherever a collection is worked on, Galaxy is out of reach before anything is installed, and the pinned collections are there
# before tox-ansible looks for them.
GIVE = /\AGive them to (?:the|each) environment\z/
older = load("ansible").select { |_, job| job["steps"] }
staged = %w[build unit integration].to_h { |stage| ["the stage #{stage}", load("gate-#{stage}")[stage]] }
older.merge(staged).each do |name, job|
  names = job["steps"].map { |item| item["name"] }
  closed = names.index("Keep Ansible Galaxy out of reach") || fail!("#{name}: Galaxy is not out of reach")
  first = job["steps"].index { |item| item["uses"].to_s.start_with?("actions/setup-python@") || item["run"].to_s.match?(/pip install|ansible-galaxy|\btox\b/) }
  fail!("#{name}: Galaxy has to be out of reach before anything is installed") unless closed < first && names.index("Checkout") < closed
  given = names.index { |item| item.match?(GIVE) } or next
  fail!("#{name}: the environments have to have the pinned collections before they run") unless
    names[0...given].any? { |item| item.match?(/\AInstall (?:the )?pinned collections\z/) } && names[0...given].include?("Take every package from a list with checksums") && names[given + 1].match?(/\ARun (?:tox-ansible \w+ environment|the \w+ tests in each environment)\z/)
end
{ "sanity" => older["sanity"], "unit" => staged["the stage unit"], "integration" => staged["the stage integration"] }.each do |name, job|
  give = job["steps"].find { |item| item["name"].match?(GIVE) }
  several = give["env"].key?("NAMES")
  environments = (several ? %w[2.21 2.20] : %w[2.21]).map { |core| "#{name}-py3.13-#{core}" }
  Dir.mktmpdir("ansible-gate-") do |dir|
    FileUtils.mkdir_p([File.join(dir, "bin"), File.join(dir, "repo"), File.join(dir, "temp/collections/ansible_collections/ansible/posix")])
    sites = environments.map { |environment| ".tox/#{environment}/lib/python3.13/site-packages/ansible_collections" }
    File.write(File.join(dir, "bin/tox"), "#!/usr/bin/env bash\n[[ \"$*\" == '--ansible -e #{environments.join(',')} --conf tox-ansible.ini --notest' ]] || exit 1\n#{sites.map { |site| "mkdir -p #{site}/an/old_one\n" }.join}")
    File.chmod(0o755, File.join(dir, "bin/tox"))
    env = { "PATH" => "#{dir}/bin:#{ENV.fetch("PATH")}", (several ? "NAMES" : "TOX_ENV") => environments.join(","), "RUNNER_TEMP" => "#{dir}/temp" }
    out, status = Open3.capture2e(env, "bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", give["run"], chdir: File.join(dir, "repo"))
    sites.each do |site|
      there = Dir.children(File.join(dir, "repo", site))
      fail!("the #{name} environment has #{there}: #{out}") unless status.success? && there == ["ansible"]
    end
  end
end

puts "ansible sources: ok"
