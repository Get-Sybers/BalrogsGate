# reusable-version.yml reads the newest version section of the changelog, and
# reusable-release-version.yml releases it once, on the default branch.
# The steps are run here against a stand-in `gh`.
require "fileutils"
require "open3"
require "tmpdir"
require "yaml"

ROOT = File.expand_path("../..", __dir__)
def load(file) = YAML.safe_load_file(File.join(ROOT, ".github/workflows", file))
WORKFLOW = load("reusable-release-version.yml")
READER = load("reusable-version.yml")
JOB = WORKFLOW.dig("jobs", "release")
READING = READER.dig("jobs", "read")
STEPS = READING.fetch("steps") + JOB.fetch("steps")

def fail!(message) = raise(message)
def script(name) = STEPS.find { |step| step["name"] == name }&.fetch("run") || fail!("no step #{name}")

# Shape: what reads and what writes are two jobs. The one that writes runs nothing of the repository's and has none of its files
# but the notes, and whoever only wants to look calls a workflow that could not write if it tried.
[WORKFLOW, READER].each { |flow| fail!("a workflow takes every permission away at the top") unless flow["permissions"] == {} }
fail!("reusable-version.yml has one job, and that may read") unless READER["jobs"].keys == ["read"] && READING["permissions"] == { "contents" => "read" }
fail!("the job that releases may write contents, and nothing else") unless JOB["permissions"] == { "contents" => "write" }
inputs, outputs = %w[inputs outputs].map { |what| ->(flow) { (flow["on"] || flow[true]).dig("workflow_call", what) } }
fail!("both take the same three inputs") unless inputs.call(WORKFLOW) == inputs.call(READER) && inputs.call(READER).keys == %w[changelog names go-modules]
fail!("the changelog must default to CHANGELOG.md") unless inputs.call(READER).dig("changelog", "default") == "CHANGELOG.md"
fail!("a release reads first, what its caller gave: #{WORKFLOW.dig('jobs', 'read')}") unless JOB["needs"] == ["read"] && WORKFLOW.dig("jobs", "read") ==
  { "name" => "Read", "uses" => "./.github/workflows/reusable-version.yml", "permissions" => { "contents" => "read" },
    "with" => inputs.call(READER).keys.to_h { |name| [name, "${{ inputs.#{name} }}"] } }
STEPS.each { |step| fail!("#{step['name']}: an input must reach a script through env") if step["run"].to_s.include?("${{") }
told = ->(flow) { outputs.call(flow).transform_values { |output| output["value"] } }
fail!("the release has to say what it did, or nobody asks Go's proxy for it") unless
  %w[jobs steps].zip([told.call(READER), READING["outputs"]]).all? { |where, given| given == %w[version notes].to_h { |name| [name, "${{ #{where}.read.outputs.#{name} }}"] } } &&
  told.call(WORKFLOW) == { "version" => "${{ jobs.read.outputs.version }}", "made" => "${{ jobs.release.outputs.made }}" } &&
  JOB["outputs"] == { "made" => "${{ steps.tag.outputs.made }}" } && STEPS.last["id"] == "tag" && STEPS.last.dig("env", "VERSION") == "${{ needs.read.outputs.version }}"
used = ->(job) { job["steps"].filter_map { |step| step["uses"]&.split("@")&.first } }
fail!("the job that releases takes the notes and nothing else: #{used.call(JOB)}") unless used.call(JOB) == ["actions/download-artifact"]
checkout, keep = %w[checkout upload-artifact].map { |name| READING["steps"].find { |step| step["uses"].to_s.start_with?("actions/#{name}@") } }
fail!("the checkout must not keep the token") unless checkout.dig("with", "persist-credentials") == false
take = JOB["steps"].find { |step| step["uses"] }
fail!("the notes that are read have to be the ones that are published") unless
  keep["with"].slice("name", "path") == { "name" => "${{ steps.read.outputs.notes }}", "path" => "${{ runner.temp }}/${{ steps.read.outputs.notes }}" } && keep.dig("with", "overwrite") == true &&
  take["with"] == { "name" => "${{ needs.read.outputs.notes }}", "path" => "${{ runner.temp }}" }
guard = JOB["steps"].first
fail!("the first step must refuse to publish from another ref") unless guard["name"] == "Only the default branch is released" && !guard.key?("if")
fail!("the token must reach these two steps alone") unless STEPS.select { |step| step.dig("env", "GH_TOKEN") }.map { |step| step["name"] } ==
  ["Say what a release would make", "Tag and release the version unless its tag is there"]

def run_step(name, env, files: {}, gh: nil)
  Dir.mktmpdir("release-version-") do |dir|
    repo = File.join(dir, "repo")
    bin = File.join(dir, "bin")
    calls = File.join(dir, "calls")
    output = File.join(dir, "output")
    FileUtils.mkdir_p([repo, bin])
    [calls, output].each { |file| File.write(file, "") }
    files.each do |path, body|
      FileUtils.mkdir_p(File.join(repo, File.dirname(path)))
      File.write(File.join(repo, path), body)
    end
    File.write(File.join(dir, "release-notes.md"), "- the notes\n")
    # The stand-in records each call and answers the tag look-up as the case says.
    File.write(File.join(bin, "gh"), <<~BASH)
      #!/usr/bin/env bash
      printf '%s\\n' "$*" >> #{calls}
      if [[ "$1" == api ]]; then
        #{gh || 'echo "{}"; exit 0'}
      fi
    BASH
    File.chmod(0o755, File.join(bin, "gh"))
    full = { "PATH" => "#{bin}:#{ENV.fetch('PATH')}", "RUNNER_TEMP" => dir, "GITHUB_OUTPUT" => output, "GITHUB_STEP_SUMMARY" => File::NULL,
             "GITHUB_REPOSITORY" => "Owner/Repo", "GITHUB_SHA" => "abc123", "GITHUB_REF" => "refs/heads/main", "NOTES" => "release-notes.md" }.merge(env)
    out, err, status = Open3.capture3(full, "bash", "--noprofile", "--norc", "-e", "-o", "pipefail", "-c", script(name), chdir: repo)
    said = File.read(output)
    notes = File.join(dir, said[/^notes=(.*)$/, 1] || "release-notes.md")
    { ok: status.success?, out: out + err, calls: File.read(calls).lines.map(&:chomp), output: said.sub(/^notes=.*\n/, ""), kept: said[/^notes=(.*)$/, 1], notes: File.read(notes) }
  end
end

# The default branch alone is released.
guarded = ->(env) { run_step("Only the default branch is released", env)[:ok] }
fail!("guard: the default branch was refused") unless guarded.call("DEFAULT_BRANCH" => "main")
fail!("guard: another branch was accepted") if guarded.call("DEFAULT_BRANCH" => "main", "GITHUB_REF" => "refs/heads/topic")
fail!("guard: a tag was accepted") if guarded.call("DEFAULT_BRANCH" => "main", "GITHUB_REF" => "refs/tags/main")
fail!("guard: an unknown default branch was accepted") if guarded.call("DEFAULT_BRANCH" => "")

# Reading: the newest version section, its notes, and the files that carry the version with it.
CHANGELOG = <<~MD
  # Changelog

  ## [Unreleased]

  - not yet

  ## [1.4.0] - 2026-12-25

  - the first line
  - the second line

  ### Fixed

  - a fix

  ## [1.3.9] - 2026-12-01

  - older
MD
read = lambda do |files, names = "", changelog = "CHANGELOG.md", modules = ""|
  run_step("Read the version and its notes", { "CHANGELOG" => changelog, "NAMES" => names, "GO_MODULES" => modules }, files: files)
end
result = read.call("CHANGELOG.md" => CHANGELOG)
fail!("read: #{result[:out]}") unless result[:ok] && result[:output] == "version=1.4.0\n"
fail!("read: the notes are the section's own text: #{result[:notes].inspect}") unless
  result[:notes] == "\n- the first line\n- the second line\n\n### Fixed\n\n- a fix\n\n"
result = read.call({ "docs/HISTORY.md" => CHANGELOG }, "", "docs/HISTORY.md")
fail!("read: a changelog at another path: #{result[:out]}") unless result[:ok] && result[:output] == "version=1.4.0\n"
# Two changelogs that are released in one run may not take each other's notes, and the same one is found again.
kept = %w[CHANGELOG.md docs/HISTORY.md docs-HISTORY.md CHANGELOG.md].map { |path| read.call({ path => CHANGELOG }, "", path)[:kept] }
fail!("read: the notes of each changelog need a name of their own: #{kept}") unless kept.all?(/\Arelease-notes-\h{12}\.md\z/) && kept.first == kept.last && kept.uniq.size == 3
{ "no changelog" => {}, "no version section" => { "CHANGELOG.md" => "# Changelog\n\n## [Unreleased]\n" },
  "a version that is not X.Y.Z" => { "CHANGELOG.md" => "## [Unreleased]\n\n## [1.4] - 2026-12-25\n\n## [1.3.9] - 2026-12-01\n" },
  "a version with a suffix" => { "CHANGELOG.md" => "## [1.4.0-rc1] - 2026-12-25\n" } }.each do |name, files|
  result = read.call(files)
  fail!("read: #{name} was accepted") if result[:ok] || !result[:out].include?("::error::") || result[:output] != ""
end
go_file = ->(version) { "package x\n\n// Version is the release.\nconst Version = \"#{version}\"\n" }
result = read.call({ "CHANGELOG.md" => CHANGELOG, "x.go" => go_file.call("1.4.0"), "galaxy.yml" => "version: 1.4.0\n" }, "x.go\n\ngalaxy.yml\n")
fail!("read: files that carry the version were rejected: #{result[:out]}") unless result[:ok]
{ "an older version" => "1.3.9", "a longer version" => "11.4.0", "a version that only starts the same" => "1.4.01", "a newer version" => "1.5.0" }.each do |name, version|
  result = read.call({ "CHANGELOG.md" => CHANGELOG, "x.go" => go_file.call(version) }, "x.go")
  fail!("read: a file carrying #{name} was accepted") if result[:ok] || result[:output] != ""
  fail!("read: the file must be named: #{result[:out]}") unless result[:out].include?("It is this file: x.go")
end
fail!("read: a named file that is not there was accepted") if read.call({ "CHANGELOG.md" => CHANGELOG }, "missing.go")[:ok]

# Go finds a version by the major version at the end of the module's path, and a release cannot be changed.
major = ->(version, path) { read.call("CHANGELOG.md" => CHANGELOG.sub("1.4.0", version), "go.mod" => "module #{path}\n\ngo 1.22\n") }
[["1.4.0", "github.com/Owner/Repo"], ["0.4.0", "github.com/Owner/Repo"], ["2.0.0", "github.com/Owner/Repo/v2"],
 ["12.1.0", "github.com/Owner/Repo/v12"], ["3.0.0", '"github.com/Owner/Repo/v3" // quoted']].each do |version, path|
  result = major.call(version, path)
  fail!("read: #{version} of #{path} was rejected: #{result[:out]}") unless result[:ok] && result[:output] == "version=#{version}\n"
end
[["2.0.0", "github.com/Owner/Repo"], ["3.0.0", "github.com/Owner/Repo/v2"], ["1.4.0", "github.com/Owner/Repo/v2"], ["0.4.0", "github.com/Owner/Repo/v3"]].each do |version, path|
  result = major.call(version, path)
  fail!("read: #{version} of #{path}, which Go would not find, was accepted") if result[:ok] || result[:output] != "" || !result[:out].include?("Go would not find version #{version}")
end

# A module in a folder is named with that folder, holds a go.mod there, and is held to the same rule.
folder = ->(names, path, version = "1.4.0") { read.call({ "CHANGELOG.md" => CHANGELOG.sub("1.4.0", version), "go/x/go.mod" => "module #{path}\n" }, "", "CHANGELOG.md", names) }
fail!("read: a module in a folder was rejected: #{folder.call("go/x\n", 'github.com/Owner/Repo/go/x')[:out]}") unless folder.call("\ngo/x\n", "github.com/Owner/Repo/go/x")[:ok]
fail!("read: the second major version of a module in a folder was rejected") unless folder.call("go/x", "github.com/Owner/Repo/go/x/v2", "2.0.0")[:ok]
fail!("read: a version Go would not find in a folder was accepted") if folder.call("go/x", "github.com/Owner/Repo/go/x", "2.0.0")[:ok]
["go", "go/x/", "./go/x", ".", "../go/x", "go//x", "-x", "go/x tools", "$(id)"].each do |names|
  result = folder.call(names, "github.com/Owner/Repo/go/x")
  fail!("read: go-modules #{names.inspect} was accepted") if result[:ok] || result[:output] != "" || !result[:out].include?("It names this one: #{names}")
end

# Releasing: once, on this run's commit, and never on an answer that is not a clear "not found".
NOT_FOUND = 'echo "gh: Not Found (HTTP 404)" >&2; exit 1'
release = lambda do |env = {}, gh = NOT_FOUND|
  run_step("Tag and release the version unless its tag is there", { "VERSION" => "1.4.0", "GO_MODULES" => "" }.merge(env), gh: gh)
end
result = release.call
fail!("release: #{result[:out]}") unless result[:ok]
fail!("release: the tag must be looked up, then made on this commit with the notes: #{result[:calls]}") unless
  result[:calls][0] == "api repos/Owner/Repo/git/ref/tags/v1.4.0" && result[:calls].size == 2 &&
  result[:calls][1].start_with?("release create v1.4.0 --repo Owner/Repo --target abc123 --title v1.4.0 --notes-file ") &&
  result[:calls][1].end_with?("/release-notes.md --generate-notes")
result = release.call({}, nil)
fail!("release: a tag that is there must not be released again: #{result[:calls]}") unless result[:ok] && result[:calls].size == 1 && result[:out].include?("already there")
result = release.call({}, 'echo "gh: Server Error (HTTP 502)" >&2; exit 1')
fail!("release: an answer that is no clear 'not found' must fail and release nothing: #{result[:calls]}") if result[:ok] || result[:calls].size != 1

# Looking: it says what a release would make, and makes nothing whatever the answer is.
look = lambda do |env = {}, gh = NOT_FOUND|
  run_step("Say what a release would make", { "VERSION" => "1.4.0", "GO_MODULES" => "" }.merge(env), gh: gh)
end
result = look.call
fail!("look: a version that is not released, with its notes: #{result}") unless
  result[:ok] && result[:calls] == ["api repos/Owner/Repo/git/ref/tags/v1.4.0"] && result[:out].include?("v1.4.0 is not there yet. A release makes it, with these notes.\n- the notes\n")
result = look.call({}, nil)
fail!("look: a version that is released: #{result}") unless result[:ok] && result[:calls].size == 1 && result[:out] == "v1.4.0 is already there: nothing to release.\n"
fail!("look: an answer that is no clear 'not found' must fail") if look.call({}, 'echo "gh: Server Error (HTTP 502)" >&2; exit 1')[:ok]

# A module in a folder gets its tag on the commit of the release, also when an earlier run ended before it.
MODULES = { "GO_MODULES" => "go\n\ntools/x\n" }.freeze
LOOK_UPS = %w[v1.4.0 go/v1.4.0 tools/x/v1.4.0].map { |tag| "api repos/Owner/Repo/git/ref/tags/#{tag}" }.freeze
tagged = ->(name, sha) { "api --method POST repos/Owner/Repo/git/refs -f ref=refs/tags/#{name}/v1.4.0 -f sha=#{sha}" }
answers = ->(there, otherwise = NOT_FOUND) { "case \"$*\" in *'--method POST'*) exit 0 ;; *'/commits/tags/v1.4.0 '*) echo def456 ;; #{there.map { |tag| "*'/tags/#{tag}'" }.join('|')}) echo '{}' ;; *) #{otherwise} ;; esac" }
result = release.call(MODULES, answers.call(["none"]))
fail!("release: each module in a folder must be tagged on this commit: #{result[:out]}#{result[:calls]}") unless
  result[:ok] && result[:calls].reject { |call| call.start_with?("release create") } == [LOOK_UPS[0], LOOK_UPS[1], tagged.call("go", "abc123"), LOOK_UPS[2], tagged.call("tools/x", "abc123")] &&
  result[:calls][1].start_with?("release create v1.4.0 ")
result = release.call(MODULES, answers.call(["v1.4.0", "go/v1.4.0"]))
fail!("release: a missing tag must go to the commit of the release that is there: #{result[:out]}#{result[:calls]}") unless
  result[:ok] && result[:calls] == [LOOK_UPS[0], LOOK_UPS[1], LOOK_UPS[2], "api repos/Owner/Repo/commits/tags/v1.4.0 --jq .sha", tagged.call("tools/x", "def456")]
result = release.call(MODULES, nil)
fail!("release: nothing is made where every tag is there: #{result[:calls]}") unless result[:ok] && result[:calls] == LOOK_UPS
result = look.call(MODULES, answers.call(["v1.4.0", "tools/x/v1.4.0"]))
fail!("look: each module's tag is looked up, and none is made: #{result[:calls]}#{result[:out]}") unless result[:ok] && result[:calls] == LOOK_UPS &&
  result[:out].lines(chomp: true) == ["v1.4.0 is already there: nothing to release.", "go/v1.4.0 is not there yet. A release makes it.", "tools/x/v1.4.0 is already there."]
result = release.call(MODULES, answers.call(["v1.4.0"], 'echo "gh: Server Error (HTTP 502)" >&2; exit 1'))
fail!("release: a module's tag that cannot be looked up must fail and make nothing: #{result[:calls]}") if result[:ok] || result[:calls] != LOOK_UPS.first(2)

# What was made is told, and only then is Go's proxy asked for it.
{ "a release" => [{}, NOT_FOUND, "true"], "a tag that was missing" => [MODULES, answers.call(["v1.4.0", "go/v1.4.0"]), "true"], "nothing" => [MODULES, nil, "false"] }.each do |what, (env, gh, made)|
  result = release.call(env, gh)
  fail!("release: #{what} has to say made=#{made}: #{result[:output]}#{result[:out]}") unless result[:ok] && result[:output] == "made=#{made}\n"
end
SERVED = WORKFLOW.dig("jobs", "served")
fail!("served: it runs after a release was made, never for a private repository, and reads only") unless
  SERVED["needs"] == %w[read release] && SERVED["if"] == "needs.release.outputs.made == 'true' && !github.event.repository.private" && SERVED["permissions"] == { "contents" => "read" }
fail!("served: the release must come from Go's proxy and from nowhere else") unless SERVED["env"] == { "GOPROXY" => "https://proxy.golang.org" }
serve = lambda do |files, go, modules = ""|
  Dir.mktmpdir("served-") do |dir|
    bin = File.join(dir, "bin")
    FileUtils.mkdir_p(bin)
    files.each { |path, body| FileUtils.mkdir_p(File.dirname(File.join(dir, path))); File.write(File.join(dir, path), body) }
    File.write(File.join(bin, "go"), "#!/usr/bin/env bash\necho \"$*\" >> #{dir}/calls\n#{go}\n")
    File.chmod(0o755, File.join(bin, "go"))
    env = { "PATH" => "#{bin}:#{ENV.fetch('PATH')}", "VERSION" => "1.4.0", "GO_MODULES" => modules, "PAUSES" => "0 0", "GITHUB_SHA" => "abc123", "GITHUB_STEP_SUMMARY" => File::NULL }
    out, status = Open3.capture2e(env, "bash", "--noprofile", "--norc", "-e", "-o", "pipefail", "-c", SERVED["steps"].last["run"], chdir: dir)
    [status.success?, out, File.exist?(File.join(dir, "calls")) ? File.readlines(File.join(dir, "calls"), chomp: true) : []]
  end
end
TWO = { "go.mod" => "module github.com/Owner/Repo\n", "go/go.mod" => "module \"github.com/Owner/Repo/go\"\n" }.freeze
there = 'case "$1" in mod) echo \'{"Origin":{"Hash":"abc123"}}\' ;; esac'
ok, out, calls = serve.call(TWO, there, "go\n")
fail!("served: #{out}#{calls}") unless ok && calls == ["mod download -json github.com/Owner/Repo@v1.4.0", "install github.com/Owner/Repo/...@v1.4.0", "mod download -json github.com/Owner/Repo/go@v1.4.0", "install github.com/Owner/Repo/go/...@v1.4.0"]
ok, out, calls = serve.call({ "README.md" => "no module\n" }, there)
fail!("served: a repository without a Go module has nothing to ask for: #{out}#{calls}") unless ok && calls.empty?
{ "another commit" => ['echo \'{"Origin":{"Hash":"fff"}}\'', "The version is spent", 1], "no answer" => ["echo '{\"Error\":\"not found\"}'; exit 1", "does not serve the release", 2],
  "a release that does not install" => ['case "$1" in mod) echo \'{"Origin":{"Hash":"abc123"}}\' ;; *) exit 1 ;; esac', "cannot be installed", 3] }.each do |what, (go, message, count)|
  ok, out, calls = serve.call({ "go.mod" => "module github.com/Owner/Repo\n" }, go)
  fail!("served: #{what} passed, or was asked for #{calls.size} times: #{out}") if ok || !out.include?(message) || calls.size != count
end

# A connection that drops while the release is installed is no broken release.
once = "case \"$1\" in mod) echo '{\"Origin\":{\"Hash\":\"abc123\"}}' ;; *) [[ -e tried ]] || { touch tried; exit 1; } ;; esac"
ok, out, calls = serve.call({ "go.mod" => "module github.com/Owner/Repo\n" }, once.gsub("tried", "$OLDPWD/tried"))
fail!("served: one dropped connection: #{calls}: #{out}") unless ok && calls.size == 3 && out.include?("is served by Go's proxy and installs.")

puts "release version: ok"
