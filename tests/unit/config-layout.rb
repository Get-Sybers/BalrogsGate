# Callers keep tool configuration under .github/ or, as the handbook lays it
# out, at the root with the same name; .github/ wins. Every step that reads a
# caller's configuration is run here against both layouts with stand-in tools.
require "fileutils"
require "open3"
require "tmpdir"
require "yaml"

ROOT = File.expand_path("../..", __dir__)
TOOLS = %w[prek gitleaks lychee typos go golangci-lint python3].freeze

def fail!(message) = raise(message)

def script(workflow, job, name)
  steps = YAML.safe_load_file(File.join(ROOT, ".github/workflows/#{workflow}")).dig("jobs", job, "steps")
  steps.find { |step| step["name"].to_s.start_with?(name) }&.fetch("run") || fail!("#{workflow}: #{job} has no step #{name}")
end

# Runs one step's script in a fresh repository; returns [success, tool calls, GITHUB_ENV, output].
def run_step(workflow, job, name, files, env: {}, chdir: ".")
  Dir.mktmpdir("config-layout-") do |dir|
    repo = File.join(dir, "repo")
    bin = File.join(dir, "bin")
    calls = File.join(dir, "calls")
    github_env = File.join(dir, "github_env")
    FileUtils.mkdir_p([repo, bin])
    File.write(calls, "")
    File.write(github_env, "")
    files.each do |path, body|
      FileUtils.mkdir_p(File.join(repo, File.dirname(path)))
      File.write(File.join(repo, path), body)
    end
    system("git", "init", "-q", repo, exception: true)
    system("git", "-C", repo, "add", "-A", exception: true)
    TOOLS.each do |tool|
      File.write(File.join(bin, tool), "#!/usr/bin/env bash\nprintf '%s' #{tool} >> #{calls}\nprintf ' %s' \"$@\" >> #{calls}\necho >> #{calls}\n")
      File.chmod(0o755, File.join(bin, tool))
    end
    full_env = { "PATH" => "#{bin}:#{ENV.fetch('PATH')}", "GITHUB_ENV" => github_env, "GITHUB_WORKSPACE" => repo,
                 "RUNNER_TEMP" => dir }.merge(env)
    out, err, status = Open3.capture3(full_env, "bash", "-e", "-o", "pipefail", "-c", script(workflow, job, name),
                                      chdir: File.join(repo, chdir))
    [status.success?, File.read(calls).lines.map(&:chomp), File.read(github_env), out + err]
  end
end

def pins(*repos)
  "repos:\n" + repos.map { |repo, rev| "  - repo: #{repo}\n    rev: #{rev}\n    hooks:\n      - id: x\n" }.join
end

MARKDOWN = "https://github.com/DavidAnson/markdownlint-cli2"
GOLANGCI = "https://github.com/golangci/golangci-lint"
ANSIBLE_LINT = "https://github.com/ansible/ansible-lint"

# Structure: tool configuration may sit under .github/; git, editor and GitHub files may not move.
BASE = %w[.editorconfig .gitattributes .gitignore LICENSE README.md .github/CODEOWNERS .github/dependabot.yml]
  .to_h { |file| [file, "x\n"] }.merge("CHANGELOG.md" => "## [Unreleased]\n").freeze
CONFIG = %w[.pre-commit-config.yaml .yamllint .markdownlint-cli2.yaml lychee.toml .gitleaks.toml].freeze
structure = ->(files, extra = "") { run_step("reusable-lint.yml", "structure", "Must-have files", files, env: { "EXTRA" => extra }).first }
root_layout = BASE.merge(CONFIG.to_h { |file| [file, "x\n"] }).merge("SECURITY.md" => "x\n")
github_layout = BASE.merge(CONFIG.to_h { |file| [".github/#{file}", "x\n"] }).merge(".github/SECURITY.md" => "x\n")
fail!("structure: the root layout was rejected") unless structure.call(root_layout)
fail!("structure: the .github/ layout was rejected") unless structure.call(github_layout)
fail!("structure: SECURITY.md under docs/ was rejected") unless structure.call(root_layout.reject { |f| f == "SECURITY.md" }.merge("docs/SECURITY.md" => "x\n"))
fail!("structure: a must-have under .github/ was rejected") unless structure.call(github_layout.merge(".github/.golangci.yml" => "x\n"), ".golangci.yml")
fail!("structure: a missing must-have was accepted") if structure.call(github_layout, ".golangci.yml")
fail!("structure: a missing .yamllint was accepted") if structure.call(github_layout.reject { |f| f == ".github/.yamllint" })
generated = github_layout.merge("CHANGELOG.md" => "# Release Notes\n")
fail!("structure: a changelog without [Unreleased] was accepted") if structure.call(generated)
fail!("structure: a changelog that antsibull-changelog writes was rejected") unless structure.call(generated.merge("changelogs/config.yaml" => "x\n"))
fail!("structure: a missing SECURITY.md was accepted") if structure.call(github_layout.reject { |f| f == ".github/SECURITY.md" })
%w[.editorconfig .gitignore].each do |file|
  moved = github_layout.reject { |f| f == file }.merge(".github/#{file}" => "x\n")
  fail!("structure: #{file} must stay at the root") if structure.call(moved)
end

# Hooks: prek runs the .github/ configuration when it exists, else the root one.
_, calls = run_step("reusable-lint.yml", "hooks", "Every hook over every file", { ".github/.pre-commit-config.yaml" => "repos: []\n", ".pre-commit-config.yaml" => "repos: []\n" })
fail!("hooks: .github/ must win: #{calls}") unless calls == ["prek run --config .github/.pre-commit-config.yaml --all-files --show-diff-on-failure"]
_, calls = run_step("reusable-lint.yml", "hooks", "Every hook over every file", { ".pre-commit-config.yaml" => "repos: []\n" })
fail!("hooks: root fallback: #{calls}") unless calls == ["prek run --config .pre-commit-config.yaml --all-files --show-diff-on-failure"]

# Secrets: the gitleaks configuration is found in either place; none is optional.
{ { ".github/.gitleaks.toml" => "", ".gitleaks.toml" => "" } => "--config .github/.gitleaks.toml",
  { ".gitleaks.toml" => "" } => "--config .gitleaks.toml", { "README.md" => "x\n" } => nil }.each do |files, flag|
  _, calls = run_step("reusable-lint.yml", "secrets", "Scan every commit", files)
  want = ["gitleaks git --log-opts=HEAD --redact --no-banner --verbose #{flag} .".squeeze(" ")]
  fail!("secrets: #{files.keys}: #{calls}") unless calls == want
end

# Docs, Markdown: the pin is read from, and prek runs, the configuration found.
{ ".github/.pre-commit-config.yaml" => { ".github/.pre-commit-config.yaml" => pins([MARKDOWN, "v0.23.3"]), ".pre-commit-config.yaml" => "repos: []\n" },
  ".pre-commit-config.yaml" => { ".pre-commit-config.yaml" => pins([MARKDOWN, "v0.23.3"]) } }.each do |config, files|
  ok, _, github_env, out = run_step("reusable-docs.yml", "markdown", "Require the markdownlint-cli2 hook", files)
  fail!("docs: pin in #{config} rejected: #{out}") unless ok && github_env == "PRE_COMMIT_CONFIG=#{config}\n"
  _, calls = run_step("reusable-docs.yml", "markdown", "Markdown style", files, env: { "PRE_COMMIT_CONFIG" => config })
  fail!("docs: markdown must run #{config}: #{calls}") unless calls == ["prek run --config #{config} --all-files --show-diff-on-failure markdownlint-cli2"]
end
ok, = run_step("reusable-docs.yml", "markdown", "Require the markdownlint-cli2 hook", { ".github/.pre-commit-config.yaml" => "repos: []\n", ".pre-commit-config.yaml" => pins([MARKDOWN, "v0.23.3"]) })
fail!("docs: a pin only in the shadowed root configuration was accepted") if ok

# Docs, links and spelling, and the nightly link check: .github/ configuration is passed, the root one is found by the tool.
[[{ ".github/lychee.toml" => "", "lychee.toml" => "" }, "--config .github/lychee.toml"], [{ "lychee.toml" => "" }, nil]].each do |files, flag|
  _, calls = run_step("reusable-docs.yml", "links", "Relative links and anchors", files)
  fail!("docs: links #{files.keys}: #{calls}") unless calls == ["lychee --offline --include-fragments --no-progress #{flag} .".squeeze(" ")]
  _, calls = run_step("reusable-links.yml", "links", "Link checker", files, env: { "GITHUB_OUTPUT" => File::NULL })
  fail!("links: #{files.keys}: #{calls}") unless calls.first.to_s.end_with?("--output lychee-report.md #{flag} .".squeeze(" "))
end
%w[_typos.toml .typos.toml typos.toml].each do |name|
  _, calls = run_step("reusable-docs.yml", "spelling", "Spelling in documentation", { ".github/#{name}" => "", "README.md" => "# R\n" })
  fail!("docs: spelling with .github/#{name}: #{calls}") unless calls == ["typos --format brief --force-exclude --config .github/#{name} -- README.md"]
end
_, calls = run_step("reusable-docs.yml", "spelling", "Spelling in documentation", { "_typos.toml" => "", "README.md" => "# R\n" })
fail!("docs: spelling with a root _typos.toml: #{calls}") unless calls == ["typos --format brief --force-exclude -- README.md"]

# The common hooks: a caller that lacks one is told which, wherever its file sits.
hooks = YAML.safe_load_file(File.join(ROOT, ".github/workflows/reusable-lint.yml")).dig("jobs", "hooks", "steps")
common = hooks.find { |step| step["name"].start_with?("The hooks that every repository runs") }
listed = common.dig("env", "COMMON").split
fail!("hooks: the common set is switched off by its own input alone") unless common["if"] == "inputs.common-hooks"
fail!("hooks: the common set is judged before the hooks run") unless hooks.index(common) < hooks.index { |step| step["name"] == "Every hook over every file" }
fail!("hooks: the common set names a hook twice, or out of order") unless listed == listed.uniq.sort
with = ->(ids) { "repos:\n" + ids.map { |id| "  - repo: local\n    hooks:\n      - id: #{id}\n" }.join }
held = ->(files) { run_step("reusable-lint.yml", "hooks", "The hooks that every repository runs", files, env: { "COMMON" => listed.join(" ") }) }
[".github/.pre-commit-config.yaml", ".pre-commit-config.yaml"].each do |config|
  ok, _, _, out = held.call(config => with.call(listed + ["one-of-its-own"]))
  fail!("hooks: the whole set in #{config} was refused: #{out}") unless ok
  ok, _, _, out = held.call(config => with.call(listed - %w[zizmor shfmt]))
  fail!("hooks: two hooks are missing in #{config}: #{out}") if ok || !out.include?("file=#{config}::") || !out.include?("not here: shfmt zizmor.")
end
ok, = held.call(".github/.pre-commit-config.yaml" => with.call(listed - ["zizmor"]), ".pre-commit-config.yaml" => with.call(listed))
fail!("hooks: the file under .github/ is the one that counts") if ok
ok, = held.call(".pre-commit-config.yaml" => with.call(listed.map { |id| id == "gitleaks" ? "gitleaks-docker" : id }))
fail!("hooks: a hook whose name only begins like a common one is another hook") if ok
own = YAML.safe_load_file(File.join(ROOT, ".github/.pre-commit-config.yaml"))["repos"].flat_map { |repo| repo["hooks"].map { |hook| hook["id"] } }
fail!("BalrogsGate, from which callers copy them, lacks the hooks #{(listed - own).join(", ")}") unless (listed - own).empty?

# Go: the golangci-lint pin and .golangci.yml are found under .github/ or at the root.
{ ".github/.pre-commit-config.yaml" => pins([GOLANGCI, "v2.14.0"]), ".pre-commit-config.yaml" => pins([GOLANGCI, "v2.14.0"]) }.each do |config, body|
  ok, _, _, out = run_step("reusable-go.yml", "lint", "Find the golangci-lint pin", { config => body }, env: { "GITHUB_OUTPUT" => "/dev/stdout" })
  fail!("go: pin in #{config}: #{out}") unless ok && out.lines.include?("rev=v2.14.0\n")
end
lint = ->(files) { run_step("reusable-go.yml", "lint", "golangci-lint", files.merge("mod/go.mod" => "module m\n"), chdir: "mod")[1] }
calls = lint.call(".github/.golangci.yml" => "version: \"2\"\n")
fail!("go: golangci-lint must use .github/.golangci.yml: #{calls}") unless
  calls.size == 2 && calls.all? { |call| call.include?("--config ") && call.include?("/repo/.github/.golangci.yml") }
calls = lint.call(".golangci.yml" => "version: \"2\"\n")
fail!("go: a root .golangci.yml is found by golangci-lint itself: #{calls}") unless calls == ["golangci-lint config verify", "golangci-lint run ./..."]

# Ansible collection gate and weekly update: the pin source and the updated file follow the same rule.
ok, calls = run_step("reusable-ansible.yml", "collection", "Install toolchain", { ".github/.pre-commit-config.yaml" => pins([ANSIBLE_LINT, "v26.9.0"]) },
                     env: { "CORE" => "2.21.5" })
fail!("ansible: pin under .github/: #{calls}") unless ok && calls.first.to_s.end_with?("ansible-lint==26.9.0")
_, calls = run_step("reusable-update.yml", "find", "Raise pre-commit hook revisions", { ".github/.pre-commit-config.yaml" => "repos: []\n" })
fail!("update: must raise the .github/ configuration: #{calls}") unless calls == ["prek update --config .github/.pre-commit-config.yaml --cooldown-days 7"]
_, calls = run_step("reusable-update.yml", "find", "Raise pre-commit hook revisions", { ".pre-commit-config.yaml" => "repos: []\n" })
fail!("update: root fallback: #{calls}") unless calls == ["prek update --config .pre-commit-config.yaml --cooldown-days 7"]

puts "config layout: ok"
