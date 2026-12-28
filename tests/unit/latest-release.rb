# reusable-latest-release.yml: a caller pins BalrogsGate's latest release, and Dependabot looks for the next one.
# Each step runs as it is written, in a repository of its own, with a stand-in for GitHub's answer.
require "fileutils"
require "open3"
require "time"
require "tmpdir"
require "yaml"

ROOT = File.expand_path("../..", __dir__)
def fail!(message) = raise(message)

LATEST = YAML.safe_load_file(File.join(ROOT, ".github/workflows/reusable-latest-release.yml"))
JOB = LATEST.dig("jobs", "latest-release")
STEP = ->(name) { JOB["steps"].find { |step| step["name"] == name }.fetch("run") }
PINS = STEP.call("Every pin names the latest release")
DEPENDABOT = STEP.call("Dependabot looks for the next one")
LINT = YAML.safe_load_file(File.join(ROOT, ".github/workflows/reusable-lint.yml"))
fail!("the check must be on unless a caller turns it off") unless LINT[true].dig("workflow_call", "inputs", "latest-release", "default") == true
fail!("the lint tier must call it, and hand on the days") unless LINT.dig("jobs", "latest-release").slice("if", "uses", "with") ==
  { "if" => "inputs.latest-release", "uses" => "./.github/workflows/reusable-latest-release.yml", "with" => { "grace-days" => "${{ inputs.latest-release-grace-days }}" } }
days = [LINT.dig(true, "workflow_call", "inputs", "latest-release-grace-days", "default"), LATEST.dig(true, "workflow_call", "inputs", "grace-days", "default")]
fail!("both must give a new release the same days: #{days}") unless days == [3, 3]

def run_step(script, files, answer: nil, grace: "3")
  Dir.mktmpdir("latest-") do |dir|
    bin = File.join(dir, ".bin")
    FileUtils.mkdir_p(bin)
    File.write(File.join(bin, "gh"), answer ? "#!/bin/sh\necho '#{answer}'\n" : "#!/bin/sh\necho 'HTTP 503' >&2\nexit 1\n")
    File.write(File.join(bin, "sleep"), "#!/bin/sh\n")
    FileUtils.chmod(0o755, Dir[File.join(bin, "*")])
    repo = File.join(dir, "repo")
    files.each do |path, body|
      FileUtils.mkdir_p(File.dirname(File.join(repo, path)))
      File.write(File.join(repo, path), body)
    end
    system("git", "init", "-q", repo, exception: true)
    system("git", "-C", repo, "add", "-A", exception: true)
    env = { "PATH" => "#{bin}:#{ENV.fetch('PATH')}", "GRACE_DAYS" => grace, "GITHUB_STEP_SUMMARY" => File::NULL, "GH_TOKEN" => "none" }
    out, err, status = Open3.capture3(env, "bash", "--noprofile", "--norc", "-e", "-o", "pipefail", "-c", script, chdir: repo)
    [status.success?, out + err]
  end
end

def days_ago(days) = (Time.now.utc - days * 86_400).iso8601
CI = ".github/workflows/ci.yml"
def workflow(*refs, name: "Get-Sybers/BalrogsGate")
  "name: CI\njobs:\n" + refs.each_with_index.map { |ref, i| "  j#{i}:\n    uses: #{name}/.github/workflows/reusable-lint.yml@#{ref}\n" }.join
end
OLD = "v1.2.0 #{days_ago(10)}".freeze
NEW = "v1.2.0 #{days_ago(1)}".freeze

ok, out = run_step(PINS, { CI => workflow("v1.2.0", "v1.2.0 # the release") }, answer: OLD)
fail!("the latest release was refused: #{out}") unless ok && out.include?("v1.2.0, of") && out.include?("2 pins read") && !out.include?("::")
ok, out = run_step(PINS, { CI => workflow("v1.2.0", "v1.1.9") }, answer: OLD)
fail!("a pin behind was accepted") if ok
fail!("the pin behind must be named with its file and line: #{out}") unless out.include?("::error file=.github/workflows/ci.yml,line=6::BalrogsGate v1.2.0 is out, and this pins v1.1.9.")
fail!("the pin that is current must not be named: #{out}") if out.include?("line=4")
ok, out = run_step(PINS, { CI => workflow("v1.1.9") }, answer: NEW)
fail!("a release of yesterday must be a warning: #{out}") unless ok && out.include?("::warning file=.github/workflows/ci.yml,line=4::")
ok, out = run_step(PINS, { CI => workflow("v1.1.9") }, answer: NEW, grace: "0")
fail!("without a grace a release counts at once: #{out}") if ok || !out.include?("::error file=")
# Numbers, not letters: 1.10 is newer than 1.9.
ok, out = run_step(PINS, { CI => workflow("v1.9.0") }, answer: "v1.10.0 #{days_ago(10)}")
fail!("1.9.0 was taken for newer than 1.10.0: #{out}") if ok
# A run may start before GitHub counts the newest release as the latest.
ok, out = run_step(PINS, { CI => workflow("v1.3.0") }, answer: OLD)
fail!("a pin ahead of GitHub's answer was refused: #{out}") unless ok
["main", "0123456789012345678901234567890123456789", "v1"].each do |ref|
  ok, out = run_step(PINS, { CI => workflow(ref) }, answer: OLD)
  fail!("#{ref} was accepted as a release") if ok || !out.include?("This is no release of BalrogsGate. Pin v1.2.0.")
end
ok, out = run_step(PINS, { CI => workflow("\"v1.1.0\"".delete("\"")).sub("uses: Get", "uses: \"Get").sub("@v1.1.0", "@v1.1.0\"") }, answer: OLD)
fail!("a quoted pin was not read: #{out}") if ok || !out.include?("this pins v1.1.0")
ok, = run_step(PINS, { CI => workflow("v1.1.0", name: "get-sybers/balrogsgate") }, answer: OLD)
fail!("a pin in lower case was not read") if ok
ok, out = run_step(PINS, { CI => "jobs:\n  a:\n    # uses: Get-Sybers/BalrogsGate/.github/workflows/reusable-lint.yml@v0.1.0\n    uses: ./.github/workflows/x.yml\n" }, answer: OLD)
fail!("a comment was read as a pin: #{out}") unless ok && out.include?("No workflow here calls a release of BalrogsGate. The latest is v1.2.0.")
ok, out = run_step(PINS, { ".github/workflows/a,b:c%.yml" => workflow("v1.0.0") }, answer: OLD)
fail!("a file name must be escaped: #{out}") if ok || !out.include?("file=.github/workflows/a%2Cb") || out.include?("a,b:c%.yml,line")
[nil, "", "null null", "main #{days_ago(1)}"].each do |answer|
  ok, out = run_step(PINS, { CI => workflow("v1.2.0") }, answer: answer)
  fail!("an answer that names no release was accepted (#{answer.inspect}): #{out}") if ok || !out.include?("::error::GitHub does not say which release")
end

ENTRY = "version: 2\nupdates:\n  - package-ecosystem: github-actions\n    directory: /\n    schedule:\n      interval: daily\n".freeze
HELD = "#{ENTRY}    cooldown:\n      default-days: 7\n".freeze
with = ->(dependabot) { { CI => workflow("v1.2.0"), ".github/dependabot.yml" => dependabot }.compact }
{ "no cooldown" => ENTRY,
  "BalrogsGate out of the cooldown" => "#{HELD}      exclude:\n        - Get-Sybers/BalrogsGate*\n",
  "the owner out of the cooldown" => "#{HELD}      exclude:\n        - actions/*\n        - get-sybers/*\n",
  "a list of directories" => ENTRY.sub("directory: /", "directories:\n      - /sub\n      - /") }.each do |name, file|
  ok, out = run_step(DEPENDABOT, with.call(file))
  fail!("Dependabot, #{name}, was refused: #{out}") unless ok
end
{ "no file" => [nil, "There is no .github/dependabot.yml"],
  "another ecosystem only" => [ENTRY.sub("github-actions", "gomod"), "Dependabot does not look at the workflows"],
  "another directory" => [ENTRY.sub("directory: /", "directory: /sub"), "Dependabot does not look at the workflows"],
  "a cooldown over everything" => [HELD, "The cooldown holds back new releases of BalrogsGate"],
  "a cooldown without BalrogsGate" => ["#{HELD}      exclude:\n        - actions/*\n", "The cooldown holds back new releases of BalrogsGate"] }.each do |name, (file, message)|
  ok, out = run_step(DEPENDABOT, with.call(file))
  fail!("Dependabot, #{name}, was accepted") if ok
  fail!("Dependabot, #{name}, must be named: #{out}") unless out.include?("::error") && out.include?(message)
end
ok, out = run_step(DEPENDABOT, { CI => "jobs: {}\n" })
fail!("a repository that does not call BalrogsGate needs no Dependabot for it: #{out}") unless ok

puts "latest release: ok"
