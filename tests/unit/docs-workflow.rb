# The documentation tier (.github/workflows/reusable-docs.yml): Markdown at the
# caller's pin, offline links and spelling over documentation only, with the
# same tool pins as the rest of BalrogsGate.
require "fileutils"
require "open3"
require "tmpdir"
require "yaml"

ROOT = File.expand_path("../..", __dir__)

def load(path) = YAML.safe_load_file(File.join(ROOT, path))
def fail!(message) = raise(message)
def step(job, name) = job.fetch("steps").find { |item| item["name"] == name } || fail!("missing step: #{name}")

docs = load(".github/workflows/reusable-docs.yml")
lint = load(".github/workflows/reusable-lint.yml")
update = load(".github/workflows/reusable-update.yml")
links = load(".github/workflows/reusable-links.yml")
jobs = docs.fetch("jobs")

fail!("reusable-docs.yml: jobs must be markdown, links, spelling and current") unless jobs.keys.sort == %w[current links markdown spelling]
jobs.each do |name, job|
  fail!("reusable-docs.yml: #{name} must only read contents") unless job["permissions"] == { "contents" => "read" }
  fail!("reusable-docs.yml: #{name} needs a timeout") unless job["timeout-minutes"].is_a?(Integer)
  checkout = job.fetch("steps").first
  fail!("reusable-docs.yml: #{name} must not persist credentials") unless checkout.dig("with", "persist-credentials") == false
  fail!("reusable-docs.yml: #{name} must be optional through its input") unless job["if"] == "inputs.#{name}"
end

# One prek and one lychee pin across BalrogsGate: raise them together.
prek_installs = [lint.dig("jobs", "hooks"), jobs.fetch("markdown"), update.dig("jobs", "find")].map { |job| step(job, "Install prek")["run"] }
fail!("prek installation differs between workflows") unless prek_installs.uniq.size == 1
fail!("prek version differs between workflows") unless [docs, lint, update].map { |w| w.dig("env", "PREK_VERSION") }.uniq.size == 1
%w[LYCHEE_VERSION LYCHEE_SHA256].each do |key|
  fail!("#{key} differs between reusable-docs.yml and reusable-links.yml") unless docs.dig("env", key) == links.dig("env", key)
end
fail!("TYPOS_SHA256 must be a SHA-256") unless docs.dig("env", "TYPOS_SHA256").to_s.match?(/\A[0-9a-f]{64}\z/)

# The lint tier no longer checks links, and leaves markdownlint-cli2 to this tier.
fail!("reusable-lint.yml: links moved to reusable-docs.yml") if lint.fetch("jobs").key?("links")
lint_inputs = (lint["on"] || lint[true]).dig("workflow_call", "inputs")
fail!("reusable-lint.yml: the links input moved to reusable-docs.yml") if lint_inputs.key?("links")
fail!("reusable-lint.yml: skip markdownlint-cli2 by default") unless lint_inputs.dig("skip-hooks", "default").split(",").include?("markdownlint-cli2")

# Markdown: the pin is checked before prek runs exactly that hook.
markdown = jobs.fetch("markdown")
names = markdown.fetch("steps").map { |item| item["name"] }
pin = names.index("Require the markdownlint-cli2 hook in .pre-commit-config.yaml")
install = names.index("Install prek")
fail!("reusable-docs.yml: check the markdownlint-cli2 pin before installing prek") unless pin && install && pin < install
fail!("reusable-docs.yml: run only the markdownlint-cli2 hook") unless
  step(markdown, "Markdown style")["run"] == 'prek run --config "$PRE_COMMIT_CONFIG" --all-files --show-diff-on-failure markdownlint-cli2'
check = step(markdown, "Require the markdownlint-cli2 hook in .pre-commit-config.yaml")["run"]
Dir.mktmpdir("docs-pin-") do |dir|
  pinned = lambda do |config|
    File.write(File.join(dir, ".pre-commit-config.yaml"), config)
    Open3.capture3({ "GITHUB_ENV" => File::NULL }, "bash", "-e", "-o", "pipefail", "-c", check, chdir: dir).last.success?
  end
  hook = ->(rev) { "repos:\n  - repo: https://github.com/DavidAnson/markdownlint-cli2\n    rev: #{rev}\n    hooks:\n      - id: markdownlint-cli2\n" }
  fail!("markdownlint-cli2 pin rejected") unless pinned.call(hook.call("v0.23.3"))
  { "branch" => hook.call("main"), "missing hook" => "repos: []\n" }.each do |name, config|
    fail!("markdownlint-cli2 #{name} accepted") if pinned.call(config)
  end
end

# Links: offline, with anchors.
fail!("reusable-docs.yml: links must stay offline") unless
  step(jobs.fetch("links"), "Relative links and anchors")["run"].include?('lychee --offline --include-fragments --no-progress "${config[@]}" .')

# Spelling: the archive is verified before install, and only documentation is read.
spelling = jobs.fetch("spelling")
install = step(spelling, "Install typos (checksum pinned)")["run"]
fail!("reusable-docs.yml: verify typos before installing it") unless
  install.index('sha256sum -c -') && install.index('sha256sum -c -') < install.index("sudo install")
script = step(spelling, "Spelling in documentation")["run"]
Dir.mktmpdir("docs-spelling-") do |dir|
  bin = File.join(dir, "bin")
  repo = File.join(dir, "repo")
  record = File.join(dir, "args")
  FileUtils.mkdir_p([bin, repo])
  File.write(File.join(bin, "typos"), "#!/usr/bin/env bash\nprintf '%s\\n' \"$@\" >> #{record}\n")
  File.chmod(0o755, File.join(bin, "typos"))
  files = { "README.md" => "# Read me\n", "docs/guide.rst" => "Guide\n", "docs/manual.adoc" => "= Manual\n",
            "docs/notes.markdown" => "# Notes\n", "main.go" => "package main\n", "docs/data.yml" => "---\n" }
  files.each do |path, body|
    FileUtils.mkdir_p(File.join(repo, File.dirname(path)))
    File.write(File.join(repo, path), body)
  end
  system("git", "init", "-q", repo, exception: true)
  system("git", "-C", repo, "add", "-A", exception: true)
  env = { "PATH" => "#{bin}:#{ENV.fetch('PATH')}" }
  _, err, status = Open3.capture3(env, "bash", "-e", "-o", "pipefail", "-c", script, chdir: repo)
  fail!("spelling step failed: #{err}") unless status.success?
  args = File.read(record).lines.map(&:chomp)
  fail!("typos must report briefly and honour the caller's excludes") unless args.first(4) == %w[--format brief --force-exclude --]
  checked = args.drop(4).sort
  fail!("typos checked #{checked}, not just documentation") unless checked == %w[README.md docs/guide.rst docs/manual.adoc docs/notes.markdown]
end

# Up to date: what no document names, and what a pull request takes away and a document still names.
CURRENT = step(jobs.fetch("current"), "The documents keep up with the files")["run"]
CALLED = "on:\n  workflow_call:\n    inputs: {}\n".freeze
FILES = { "README.md" => "Run `cmd/one`, call reusable-a.yml, take the role ns.col.my_role. [Guide](docs/guide.md), see tools/helper_x.py.\n",
          "docs/guide.md" => "# Guide\n", "docs/README.md" => "# Pages\n", "docs/adr/1.md" => "# One\n", "go.mod" => "module x\n", "cmd/one/main.go" => "",
          ".github/workflows/reusable-a.yml" => CALLED, ".github/workflows/ci.yml" => "on: push\njobs: {}\n", "tools/helper_x.py" => "",
          "col/galaxy.yml" => "", "col/roles/my_role/README.md" => "# my_role\n", "col/roles/my_role/tasks/main.yml" => "", "CHANGELOG.md" => "tools/old_x.py\n",
          "other/roles/plain/tasks/main.yml" => "", "other/cmd/tool/main.go" => "", "testdata/go.mod" => "", "testdata/cmd/fake/main.go" => "" }.freeze
def current(change = {}, gone: [], event: "pull_request")
  Dir.mktmpdir("docs-current-") do |dir|
    repo = File.join(dir, "repo")
    git = ->(*words) { system("git", "-C", repo, "-c", "user.name=t", "-c", "user.email=t@example.invalid", *words, exception: true) }
    write = lambda do |files|
      files.each do |path, body|
        FileUtils.mkdir_p(File.join(repo, File.dirname(path)))
        File.write(File.join(repo, path), body)
      end
      git.call("add", "-A")
      git.call("commit", "-q", "--allow-empty", "-m", "change")
    end
    system("git", "init", "-q", repo, exception: true)
    write.call(FILES)
    gone.each { |path| FileUtils.rm_r(File.join(repo, path)) }
    write.call(change)
    out, err, status = Open3.capture3({ "EVENT" => event, "RUNNER_TEMP" => dir }, "bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", CURRENT, chdir: repo)
    fail!("documents: #{err}") unless err.empty?
    [status.success?, out.scan(/^::error file=([^,]*),line=(\d+),title=Documents::(.*)$/)]
  end
end
README = FILES.fetch("README.md")
{ "all named" => [{}], "no document at all" => [{ "a.txt" => "" }, FILES.keys.grep(/\.md\z/)],
  "gone, and the documents with it" => [{ "README.md" => README.sub(", see tools/helper_x.py", "") }, ["tools/helper_x.py"]],
  "gone, and only the changelog tells" => [{ "tools/new.py" => "", "README.md" => README.sub("tools/helper_x.py", "it"), "CHANGELOG.md" => "helper_x.py is gone\n" }, ["tools/helper_x.py"]],
  "a plain word that is gone" => [{ "README.md" => "#{README}main tool\n" }, ["other/cmd/tool"]],
  "a folder that is no role, gone" => [{ "tools2/helper_x.py" => "", "README.md" => README.sub("tools/helper_x.py", "tools/ of yours") }, ["tools/helper_x.py"]],
  "a role that lives on as a play" => [{ "col/playbooks/my_role.yml" => "" }, ["col/roles/my_role"]],
  "gone, on a push" => [{}, ["tools/helper_x.py"], "push"] }.each do |name, (change, gone, event)|
  passed, errors = current(change, gone: gone || [], event: event || "pull_request")
  fail!("documents: #{name}: #{errors}") unless passed && errors.empty?
end
{ "a new command" => [{ "cmd/two/main.go" => "", "cmd/two/README.md" => "# two\n" }, [], [["cmd/two", "1", "No document names the command two."]]],
  "a new role" => [{ "col/roles/my_other/README.md" => "# my_other\n" }, [], [["col/roles/my_other", "1", "No document names the role my_other."]]],
  "a new workflow" => [{ ".github/workflows/b.yaml" => CALLED, "docs/guide.md" => "ab.yaml, b.yaml-x\n" }, [], [[".github/workflows/b.yaml", "1", "No document names the reusable workflow b.yaml."]]],
  "a new page" => [{ "docs/how,to.md" => "how,to.md\n" }, [], [["docs/how%2Cto.md", "1", "No document names the page how,to.md."]]],
  "a file that is gone" => [{}, ["tools/helper_x.py"], [["README.md", "1", "This names tools/helper_x.py, which the pull request takes away."]]],
  "a file that moved" => [{ "tools/helper_y.py" => "", "docs/guide.md" => "# Guide\n\nRun helper_x.py.\n", "README.md" => README.sub("tools/helper_x.py", "it") }, ["tools/helper_x.py"],
                          [["docs/guide.md", "3", "This names tools/helper_x.py, which the pull request takes away."]]],
  "a role that is gone" => [{}, ["col/roles/my_role"], [["README.md", "1", "This names col/roles/my_role, which the pull request takes away."]]] }.each do |name, (change, gone, expected)|
  passed, errors = current(change, gone: gone)
  fail!("documents: #{name}: passed is #{passed}, #{errors}") unless !passed && errors == expected
end

# Callers: every template lints documentation with the same release tag.
Dir[File.join(ROOT, "templates/ci-*.yml")].each do |path|
  job = YAML.safe_load_file(path).dig("jobs", "docs") || fail!("#{path}: no docs job")
  fail!("#{path}: docs must call reusable-docs.yml at the release tag") unless
    job["uses"] == "Get-Sybers/BalrogsGate/.github/workflows/reusable-docs.yml@REPLACE_WITH_BALROGSGATE_VERSION"
  fail!("#{path}: docs must only read contents") unless job["permissions"] == { "contents" => "read" }
end
puts "docs workflow: ok"
