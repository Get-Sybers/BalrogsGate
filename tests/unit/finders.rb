# What the stages Build, Unit, Vuln and Integration find by themselves in a repository. The steps of each `find` job run here one
# after the other, as GitHub runs them, in small repositories and with a stand-in that answers as Bake does.
require "fileutils"
require "json"
require "open3"
require "tmpdir"
require "yaml"

ROOT = File.expand_path("../..", __dir__)
def fail!(message) = raise(message)
GATES = %w[build unit vuln integration].to_h { |stage| [stage, YAML.safe_load_file(File.join(ROOT, ".github/workflows/reusable-gate-#{stage}.yml"))] }.freeze
INPUTS = GATES.transform_values { |gate| (gate["on"] || gate[true]).dig("workflow_call", "inputs").transform_values { |input| input["default"].to_s } }.freeze
# `docker buildx bake --file F --print T` for a file that holds the answer itself.
DOCKER = "#!/usr/bin/env bash\n[[ \"$1 $2 $3 $5\" == 'buildx bake --file --print' ]] || { echo \"unexpected: $*\" >&2; exit 9; }\nsed 's/^# //' \"$4\"\n".freeze

# Runs the finder of one stage; returns [the jobs, or nil where it failed, the output, the list that Build has kept].
def find(stage, files, given = {}, kept: nil, repository: "Owner/Repo")
  Dir.mktmpdir("finders-") do |dir|
    repo, bin, temp = %w[repo bin temp].map { |name| File.join(dir, name) }
    FileUtils.mkdir_p([repo, bin, temp])
    File.write(File.join(bin, "docker"), DOCKER, perm: 0o755)
    files.each do |path, text|
      FileUtils.mkdir_p(File.join(repo, File.dirname(path)))
      File.write(File.join(repo, path), text)
    end
    system("git", "init", "-q", repo, exception: true)
    system("git", "-C", repo, "add", "-A", exception: true)
    inputs, outputs, said = INPUTS.fetch(stage).merge(given), {}, +""
    GATES.fetch(stage).dig("jobs", "find", "steps").each do |step|
      # What Build has left is taken up by its name.
      if step["uses"].to_s.start_with?("actions/download-artifact@") && !outputs.dig("list", "list").to_s.empty?
        list = kept&.fetch(outputs.dig("list", "list"), nil) or return [nil, "Artifact not found for name: #{outputs.dig('list', 'list')}", nil]
        File.write(File.join(temp, outputs.dig("list", "list")), list)
      end
      next unless step["run"]
      output = File.join(dir, "output")
      File.write(output, "")
      env = (step["env"] || {}).transform_values { |value| value.gsub(/\$\{\{ inputs\.([\w-]+) \}\}/) { inputs.fetch($1) }.gsub(/\$\{\{ steps\.([\w-]+)\.outputs\.([\w-]+)(?: \|\| '([^']*)')? \}\}/) { outputs.dig($1, $2).to_s.then { |said_| said_.empty? ? $3.to_s : said_ } } }
      env = { "PATH" => "#{bin}:#{ENV.fetch('PATH')}", "GITHUB_OUTPUT" => output, "RUNNER_TEMP" => temp, "GITHUB_REPOSITORY" => repository, "GITHUB_STEP_SUMMARY" => File::NULL }.merge(env)
      out, status = Open3.capture2e(env, "bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", step["run"], chdir: repo)
      said << out
      return [nil, said, nil] unless status.success?
      outputs[step["id"]] = File.read(output).lines.to_h { |line| line.chomp.split("=", 2) } if step["id"]
    end
    left = outputs.dig("images", "images").to_s == "[]" || !outputs["images"] ? nil : { outputs.dig("images", "list") => File.read(File.join(temp, outputs.dig("images", "list"))) }
    [JSON.parse(outputs.dig("jobs", "jobs")), said, left]
  end
end
shown = ->(jobs) { jobs&.map { |job| "#{job['technology']} / #{job['task']}" } }
def refused!(what, message, stage, files, given = {}, **more)
  jobs, out, = find(stage, files, given, **more)
  fail!("#{what}: it was accepted: #{jobs}") if jobs
  fail!("#{what}: it has to say #{message.inspect}: #{out}") unless out.include?(message)
  fail!("#{what}: a name passed for a command: #{out}") if out.lines.any? { |line| line.start_with?("::add-mask") }
end

# Nothing is here: each stage says so by name, and GitHub shows no job without one.
{ "build" => "build", "unit" => "test", "vuln" => "search", "integration" => "try" }.each do |stage, verb|
  jobs, out, = find(stage, { "README.md" => "x\n" })
  fail!("#{stage}: nothing here: #{jobs}: #{out}") unless jobs == [{ "os" => "ubuntu-24.04", "technology" => "Repository", "task" => "nothing here to #{verb}" }]
  refused!("#{stage}: one that was asked for", "::error::technology is Go, and nothing of it is here to #{verb}.", stage, { "README.md" => "x\n" }, { "technology" => "Go" })
end

# Go: every module that is the repository's own, by the last part of its folder, or by all of it where that is not enough.
mod = ->(*folders) { folders.to_h { |folder| ["#{folder}/go.mod".delete_prefix("./"), "module x\n"] } }
strangers = mod.call("testdata", "a/testdata/x", "vendor/x", "third_party/y", "b/node_modules/z")
jobs, = find("build", mod.call(".", "tools/one", "a/two", "b/two").merge(strangers), { "go-platforms" => '["ubuntu-24.04","windows-2025"]' })
fail!("Build: the modules: #{shown.call(jobs)}") unless shown.call(jobs).sort ==
  ["Repo", "a/two", "b/two", "one"].flat_map { |name| ["on ubuntu-24.04", "on windows-2025", "as a release"].map { |how| "Go / #{name} #{how}" } }.sort
one = jobs.select { |job| job["folder"] == "tools/one" }
fail!("Build: a module is built where it is asked to, and go generate is run once: #{one}") unless
  one.map { |job| job.values_at("os", "how", "first") } == [["ubuntu-24.04", "checkout", true], ["windows-2025", "checkout", false], ["ubuntu-24.04", "release", nil]]
jobs, = find("unit", mod.call(".", "tools/one").merge(strangers), { "go-platforms" => '["macos-15"]' })
fail!("Unit: the modules: #{jobs}") unless shown.call(jobs) == ["Go / Repo on macos-15", "Go / one on macos-15"] && jobs.all? { |job| job["os"] == "macos-15" }
jobs, = find("vuln", mod.call(".", "tools/one").merge(strangers))
fail!("Vuln: the modules: #{jobs}") unless jobs.map { |job| job.values_at("task", "folder", "os") } == [["Repo", ".", "ubuntu-24.04"], ["one", "tools/one", "ubuntu-24.04"]]
%w[build unit vuln].each { |stage| refused!("#{stage}: a folder that is no name", "::error::A folder with a go.mod may use letters", stage, mod.call("bad dir\n::add-mask::x")) }

# Ansible: every collection, each with the toolchain that is nearest to it.
collection = lambda do |folder, *files|
  ["galaxy.yml", *files].to_h { |file| ["#{folder}/#{file}".delete_prefix("./"), "x\n"] }
end
both = collection.call("c/a", "test-requirements.txt", "requirements.txt").merge(collection.call("c/b", "requirements.txt"), collection.call("c/c"), collection.call("testdata/d"), { "test-requirements.txt" => "x\n" })
jobs, out, = find("build", both)
fail!("Build: the collections: #{jobs}: #{out}") unless jobs.map { |job| job.values_at("technology", "task", "folder", "requirements") } ==
  [%w[Ansible a c/a c/a/test-requirements.txt], %w[Ansible b c/b c/b/requirements.txt], %w[Ansible c c/c test-requirements.txt]]
jobs, = find("build", collection.call(".", "requirements.txt"))
fail!("Build: a repository that is a collection: #{jobs}") unless jobs.map { |job| job.values_at("task", "folder", "requirements") } == [%w[Repo . requirements.txt]]
jobs, = find("build", both.merge(mod.call(".")), { "technology" => "Ansible", "ansible-collection" => "c/b", "ansible-requirements" => "ci/pins.txt" })
fail!("Build: one collection alone, with the file that was named: #{jobs}") unless jobs.map { |job| job.values_at("task", "requirements") } == [%w[b ci/pins.txt]]
refused!("a collection without a toolchain", "::error::The collection b has no test-requirements.txt or requirements.txt", "build", collection.call("c/b"))
refused!("a folder without a collection", "::error::ansible-collection has to be the folder of a collection", "unit", both, { "ansible-collection" => "c" })

# Unit and Integration take what has tests of their kind, and nothing of the others.
parts = collection.call("a", "requirements.txt", "tox-ansible.ini", "tests/unit/test_a.py", "tests/integration/test_a.py", "extensions/molecule/one/molecule.yml", "extensions/molecule/shared/destroy.yml")
bare = collection.call("b", "requirements.txt", "tox-ansible.ini", "extensions/molecule/shared/destroy.yml").merge(collection.call("c", "requirements.txt", "tests/unit/test_c.py", "tests/integration/test_c.py"))
jobs, = find("unit", parts.merge(bare))
fail!("Unit: the collections with unit tests: #{shown.call(jobs)}") unless shown.call(jobs) == ["Ansible / a"]
jobs, = find("integration", parts.merge(bare))
fail!("Integration: the collections: #{jobs}") unless jobs.map { |job| job.values_at("task", "how") } == [["a with Molecule", "molecule"], ["a with tox", "tox"]]
{ "ansible-molecule" => ["Ansible / a with tox"], "ansible-tox" => ["Ansible / a with Molecule"] }.each do |switch, left|
  jobs, = find("integration", parts, { switch => "false" })
  fail!("Integration: #{switch} is off: #{shown.call(jobs)}") unless shown.call(jobs) == left
end

# Shell: one job for every bats file, and none for those of somebody else.
jobs, = find("unit", { "test/a.bats" => "x\n", "b.bats" => "x\n" })
fail!("Unit: the shell tests: #{shown.call(jobs)}") unless shown.call(jobs) == ["Shell / bats"]
jobs, = find("unit", { "vendor/bats/a.bats" => "x\n" })
fail!("Unit: the shell tests of somebody else: #{shown.call(jobs)}") unless shown.call(jobs) == ["Repository / nothing here to test"]

# Images: Build finds those of every Bake file and keeps a list of them. The stages behind it take that list, and look for none.
printed = lambda do |*names, group: true|
  "# #{JSON.generate({ 'group' => { 'default' => { 'targets' => group ? names : ['default'] } }, 'target' => names.to_h { |name| [name, { 'context' => name, 'dockerfile' => 'Dockerfile' }] } })}\n"
end
images = { "docker-bake.hcl" => printed.call("app", "tool"), "app/Dockerfile" => "FROM scratch\n", "tool/Dockerfile" => "FROM scratch\n", "deep/er/docker-bake.hcl" => printed.call("app"), "vendor/x/docker-bake.hcl" => "nonsense\n" }
jobs, out, kept = find("build", images)
fail!("Build: the images: #{jobs}: #{out}") unless jobs.map { |job| job.values_at("task", "image", "file", "artifact") } ==
  [["app of deep/er/docker-bake.hcl", "app", "deep/er/docker-bake.hcl", "image-deep_er-app.tar.gz"], ["app of docker-bake.hcl", "app", "docker-bake.hcl", "image-app.tar.gz"], %w[tool tool docker-bake.hcl image-tool.tar.gz]] && kept.keys == ["images.json"]
{ "vuln" => {}, "integration" => {} }.each_key do |stage|
  jobs, = find(stage, images, kept: kept)
  fail!("#{stage}: the images that Build has made: #{jobs}") unless jobs.map { |job| job.values_at("technology", "task", "artifact") } ==
    [["Container", "app of deep/er/docker-bake.hcl", "image-deep_er-app.tar.gz"], ["Container", "app of docker-bake.hcl", "image-app.tar.gz"], %w[Container tool image-tool.tar.gz]]
  refused!("#{stage} without Build in front of it", "Artifact not found for name: images", stage, images)
  jobs, = find(stage, images.merge(mod.call("."), parts), { "technology" => stage == "vuln" ? "Go" : "Ansible" })
  fail!("#{stage}: images were not asked for: #{shown.call(jobs)}") if jobs.nil? || jobs.any? { |job| job["technology"] == "Container" }
end
# Two calls in one run, each for a Bake file of its own, keep two lists.
lists = [["docker-bake.hcl", "default"], ["deep/er/docker-bake.hcl", "default"]].map do |file, target|
  given = { "technology" => "Container", "bake-file" => file, "bake-target" => target }
  jobs, out, kept = find("build", images.merge(mod.call(".")), given)
  fail!("Build: one Bake file alone: #{jobs}: #{out}") unless jobs && jobs.all? { |job| job["file"] == file }
  same, = find("vuln", images, given, kept: kept)
  fail!("Vuln: the list that Build has kept for this file: #{same}") unless same && same.size == jobs.size
  kept.keys.first
end
fail!("the lists have the names #{lists}") unless lists.uniq.size == 2 && lists.all? { |name| name.match?(/\Aimages-[A-Za-z0-9._-]+\.json\z/) }

puts "finders: ok"
