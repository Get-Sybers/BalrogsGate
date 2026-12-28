# What holds a collection's requirements.yml, and what raises it: a dependency is pinned to the full commit of a release inside its
# bound, because a tag can be moved. A stand-in has the place of Git.
require "fileutils"
require "open3"
require "tmpdir"
require "yaml"

ROOT = File.expand_path("../..", __dir__)
def fail!(message) = raise(message)
FOLDERS = Dir[File.join(ROOT, "ansible_collections/get_sybers/*/scripts"), File.join(ROOT, "tests/collections/ansible_collections/get_sybers/*/scripts")].freeze
%w[check_pins.py upgrade_pins.py].each do |name|
  copies = FOLDERS.map { |folder| File.join(folder, name) }.select { |file| File.file?(file) }
  fail!("#{name} is not the same everywhere: #{copies}") unless copies.size >= 4 && copies.map { |file| File.read(file) }.uniq.size == 1
end

A, B, C, OBJECT = %w[a b c d].map { |letter| letter * 40 }.freeze
# 2.2.0 and 3.0.0 are plain tags. 2.3.0 is an annotated one, whose commit Git lists second.
TAGS = "#{A}\trefs/tags/2.2.0\n#{OBJECT}\trefs/tags/2.3.0\n#{B}\trefs/tags/2.3.0^{}\n#{C}\trefs/tags/3.0.0\n#{C}\trefs/tags/2.4.0-rc1\n".freeze
GIT = <<~'SH'.freeze
  #!/usr/bin/env bash
  # ls-remote [--tags] <repository> [<reference>...]
  [[ "$1" == ls-remote ]] || exit 1
  shift
  [[ "$1" == --tags ]] && shift
  [[ "$1" == https://github.com/ansible-collections/ansible.posix.git ]] || exit 128
  shift
  (($#)) || { cat "$TAGS"; exit; }
  while IFS=$'\t' read -r commit name; do for asked in "$@"; do [[ "$name" == "$asked" ]] && printf '%s\t%s\n' "$commit" "$name"; done; done < "$TAGS"
  exit 0
SH
def pinned(version, name = "https://github.com/ansible-collections/ansible.posix.git") = "---\n# What it needs.\ncollections:\n  - name: #{name}\n    type: git\n    version: #{version}\n"
def run(script, requirements, *flags, bound: ">=2.2.0,<3.0.0", role: "2.19.0")
  Dir.mktmpdir("pins-") do |dir|
    FileUtils.mkdir_p([File.join(dir, "bin"), File.join(dir, "c/meta"), File.join(dir, "c/roles/x/meta")])
    File.write(File.join(dir, "bin/git"), GIT, perm: 0o755)
    File.write(File.join(dir, "tags"), TAGS)
    File.write(File.join(dir, "c/galaxy.yml"), YAML.dump("dependencies" => { "ansible.posix" => bound }))
    File.write(File.join(dir, "c/meta/runtime.yml"), YAML.dump("requires_ansible" => ">=2.19.0"))
    File.write(File.join(dir, "c/roles/x/meta/main.yml"), YAML.dump("galaxy_info" => { "min_ansible_version" => role }))
    File.write(File.join(dir, "c/requirements.yml"), requirements)
    env = { "PATH" => "#{dir}/bin:#{ENV.fetch('PATH')}", "TAGS" => File.join(dir, "tags") }
    out, status = Open3.capture2e(env, "python3", File.join(ROOT, "ansible_collections/get_sybers/pre_commit/scripts", script), "--root", File.join(dir, "c"), *flags)
    [status.success?, out, File.read(File.join(dir, "c/requirements.yml"))]
  end
end

# What may stand there.
[["#{A} # 2.2.0"], ["#{B} # 2.3.0"], ["\"#{B}\"  # 2.3.0"]].each do |(version)|
  ok, out, = run("check_pins.py", pinned(version), "--resolve-git")
  fail!("#{version} was refused: #{out}") unless ok && out == "pins: ok\n"
end
# What may not, and why.
{ "a tag" => ['"2.2.0"', {}, "has to be at a full commit, with its release as a comment"], "a commit that says no release" => [A, {}, "has to be at a full commit, with its release as a comment"],
  "a short commit" => ["#{A[0, 12]} # 2.2.0", {}, "has to be at a full commit"], "a release outside the bound" => ["#{C} # 3.0.0", {}, "ansible.posix is at 3.0.0, outside >=2.2.0,<3.0.0"],
  "a release that is another commit" => ["#{A} # 2.3.0", {}, "2.3.0 of https://github.com/ansible-collections/ansible.posix.git is #{B}, and not #{A}"],
  "the object of a tag" => ["#{OBJECT} # 2.3.0", {}, "is #{B}, and not #{OBJECT}"], "a release that is not there" => ["#{A} # 2.9.9", {}, "is not there, and not #{A}"],
  "a bound without an end" => ["#{A} # 2.2.0", { bound: ">=2.2.0" }, "has to ask for >=x.y.z,<next-major"], "no bound" => ["#{A} # 2.2.0", { bound: "main" }, "which is no bound"],
  "a role that asks for another Ansible" => ["#{A} # 2.2.0", { role: "2.18.0" }, "x: min_ansible_version is 2.18.0"] }.each do |what, (version, given, message)|
  ok, out, = run("check_pins.py", pinned(version), "--resolve-git", **given)
  fail!("#{what}: #{out}") if ok || !out.include?(message)
end
ok, out, = run("check_pins.py", "---\ncollections: []\n")
fail!("a dependency without a pin: #{out}") if ok || !out.include?("ansible.posix has no pin")

# The raise takes the highest release inside the bound, writes its commit and its name, and touches nothing else.
["\"2.2.0\"", "#{A} # 2.2.0", "#{A}"].each do |before|
  ok, out, after = run("upgrade_pins.py", pinned(before))
  fail!("the raise of #{before}: #{out}#{after}") unless ok && after == pinned("#{B} # 2.3.0") && out.include?("2.3.0, #{B}")
end
ok, out, after = run("upgrade_pins.py", pinned("#{B} # 2.3.0"))
fail!("a raise of what is newest: #{out}") unless ok && out.empty? && after == pinned("#{B} # 2.3.0")
ok, _, after = run("upgrade_pins.py", pinned("#{B} # 2.3.0"), bound: ">=2.2.0,<4.0.0")
fail!("the bound alone holds a version back: #{after}") unless ok && after == pinned("#{C} # 3.0.0")
puts "collection pins: ok"
