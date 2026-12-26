# reusable-openssf.yml: a vulnerability can really be reported, and the OpenSSF scan is there.
# Each step runs as it is written, in a repository of its own, with a stand-in for GitHub's answers.
require "fileutils"
require "open3"
require "tmpdir"
require "yaml"

ROOT = File.expand_path("..", __dir__)
def fail!(message) = raise(message)

JOB = YAML.safe_load_file(File.join(ROOT, ".github/workflows/reusable-openssf.yml")).dig("jobs", "practices")
STEP = ->(name) { JOB["steps"].find { |step| step["name"] == name } || fail!("no step #{name}") }
LINT = YAML.safe_load_file(File.join(ROOT, ".github/workflows/reusable-lint.yml"))
fail!("the lint tier must call it unless a caller turns it off") unless LINT[true].dig("workflow_call", "inputs", "openssf", "default") == true &&
  LINT.dig("jobs", "openssf").slice("if", "uses") == { "if" => "inputs.openssf", "uses" => "./.github/workflows/reusable-openssf.yml" }
fail!("the scan is asked of a public repository alone") unless STEP.call("The OpenSSF scan is there")["if"] == "steps.repository.outputs.private == 'false'"

def git(repo, *args) = system("git", "-C", repo, "-c", "user.name=t", "-c", "user.email=t@example.invalid", *args, exception: true)

def run_step(name, files, private_: "false", form: "true", commit: nil)
  Dir.mktmpdir("openssf-") do |dir|
    bin, repo, output = %w[bin repo output].map { |item| File.join(dir, item) }
    FileUtils.mkdir_p([bin, repo])
    File.write(output, "")
    File.write(File.join(bin, "gh"), "#!/bin/sh\ncase \"$*\" in\n  \"api repos/Owner/Repo --jq .private\") echo '#{private_}' ;;\n" \
                                     "  \"api repos/Owner/Repo/private-vulnerability-reporting --jq .enabled\") echo '#{form}' ;;\n  *) exit 1 ;;\nesac\n")
    FileUtils.chmod(0o755, File.join(bin, "gh"))
    files.each do |path, body|
      FileUtils.mkdir_p(File.dirname(File.join(repo, path)))
      File.write(File.join(repo, path), body)
    end
    if commit
      git(repo, "init", "-q")
      git(repo, "add", "-A")
      commit.call(repo)
      git(repo, "commit", "-q", "-m", "all of it")
    end
    env = { "PATH" => "#{bin}:#{ENV.fetch('PATH')}", "GITHUB_REPOSITORY" => "Owner/Repo", "GITHUB_OUTPUT" => output, "PRIVATE" => private_, "RUNNER_TEMP" => dir }
    out, err, status = Open3.capture3(env, "bash", "--noprofile", "--norc", "-e", "-o", "pipefail", "-c", STEP.call(name).fetch("run"), chdir: repo)
    [status.success?, out + err, File.read(output)]
  end
end

{ "true" => true, "false" => true, "" => false, "null" => false }.each do |answer, good|
  ok, out, written = run_step("Public or private", {}, private_: answer)
  fail!("visibility #{answer.inspect}: #{out}") unless ok == good && written == (good ? "private=#{answer}\n" : "")
end

REPORT = "A vulnerability can be reported"
LINK = "https://github.com/Owner/Repo/security/advisories/new"
GOOD = "# Security\n\nReport a vulnerability [here](#{LINK}). You get an answer within 14 days.\n".freeze
[".github/SECURITY.md", "SECURITY.md", "docs/SECURITY.md"].each do |file|
  ok, out, = run_step(REPORT, { file => GOOD })
  fail!("a good policy as #{file} was refused: #{out}") unless ok && out.empty?
end
[GOOD.downcase, GOOD.sub("14 days", "5 working days"), GOOD.sub("14 days", "2 weeks")].each { |policy| fail!("refused: #{policy}") unless run_step(REPORT, { "SECURITY.md" => policy }).first }
{ "no policy" => [{}, "There is no SECURITY.md"], "no link" => [{ "SECURITY.md" => GOOD.sub(LINK, "the form") }, "has to link the form"],
  "the form of another repository" => [{ "SECURITY.md" => GOOD.sub("Owner/Repo", "Owner/Other") }, "has to link the form"],
  "no time" => [{ "SECURITY.md" => GOOD.sub("within 14 days", "soon") }, "by when a report is answered"], "no days at all" => [{ "SECURITY.md" => GOOD.sub("14", "0") }, "by when a report is answered"],
  "no word of vulnerabilities" => [{ "SECURITY.md" => GOOD.sub("a vulnerability", "it") }, "does not speak of vulnerabilities"],
  "GitHub reads .github/ first" => [{ ".github/SECURITY.md" => "Soon.\n", "SECURITY.md" => GOOD }, "file=.github/SECURITY.md::"] }.each do |case_, (files, message)|
  ok, out, = run_step(REPORT, files)
  fail!("#{case_} was accepted, or for another reason refused: #{out}") if ok || !out.include?(message)
end
ok, out, = run_step(REPORT, { "SECURITY.md" => GOOD }, form: "false")
fail!("a form that is switched off was accepted: #{out}") if ok || !out.include?("is switched off")
ok, out, = run_step(REPORT, { "SECURITY.md" => GOOD }, form: "")
fail!("no answer about the form was accepted: #{out}") if ok
ok, out, = run_step(REPORT, { "SECURITY.md" => GOOD.sub("[here](#{LINK})", "to its owner") }, private_: "true", form: "false")
fail!("a private repository has no form and needs none: #{out}") unless ok

SCAN = "The OpenSSF scan is there"
uses = ->(line) { { ".github/workflows/scan.yml" => "jobs:\n  a:\n    steps:\n      - #{line}\n" } }
fail!("the scan was not seen") unless run_step(SCAN, uses.call("uses: ossf/scorecard-action@0123 # v2")).first
["uses: actions/checkout@0123", "# uses: ossf/scorecard-action@0123", "run: echo ossf/scorecard-action@0123"].each { |line| fail!("#{line} was taken for the scan") if run_step(SCAN, uses.call(line)).first }

# An archive lacks what .gitattributes keeps out of it, and the scan says nothing about a file it never saw.
SIGHT = "The OpenSSF scan sees every file"
fail!("the scan is asked of a public repository alone") unless STEP.call(SIGHT)["if"] == "steps.repository.outputs.private == 'false'"
scan_by = ->(mode, file = "scan.yml") { { ".github/workflows/#{file}" => "jobs:\n  a:\n    steps:\n      - run: ls\n      - uses: ossf/scorecard-action@0123 # v2\n#{"        with:\n          file_mode: #{mode}\n" if mode}" } }
hidden = { ".gitattributes" => ".github/ export-ignore\n" }
one_test = { ".gitattributes" => "/fuzz_test.go export-ignore\n", "fuzz_test.go" => "package a\n" }
plain = ->(_repo) {}
{ "nothing is kept out" => [scan_by.call(nil), true], "names of every kind" => [scan_by.call(nil).merge("a b.txt" => "", "ü.txt" => "", "a\nb.txt" => ""), true],
  "a clone" => [scan_by.call("git").merge(hidden), true], "no scan at all, which the step before reports" => [hidden, true],
  "the workflows are kept out" => [scan_by.call(nil).merge(hidden), false], "an archive by name" => [scan_by.call("archive").merge(hidden), false],
  "one test is kept out" => [scan_by.call(nil).merge(one_test), false], "one of two scans clones" => [scan_by.call("git").merge(scan_by.call(nil, "z.yaml"), hidden), false],
  "a workflow that cannot be read" => [scan_by.call("git").merge(".github/workflows/z.yml" => "jobs: [\n").merge(hidden), false] }.each do |case_, (files, good)|
  ok, out, = run_step(SIGHT, files, commit: plain)
  fail!("#{case_}: #{ok ? 'accepted' : "refused: #{out}"}") unless ok == good
  fail!("#{case_}: the reason is missing: #{out}") unless good || case_.include?("cannot be read") || out.include?("Give ossf/scorecard-action 'file_mode: git'")
end
ok, out, = run_step(SIGHT, scan_by.call("git").merge(scan_by.call(nil, "z.yaml"), hidden), commit: plain)
fail!("the scan that misses files is not named: #{out}") unless !ok && out.include?("file=.github/workflows/z.yaml::.gitattributes keeps 2 of 3 files")
submodule = ->(repo) { git(repo, "update-index", "--add", "--cacheinfo", "160000,#{'1' * 40},sub") }
ok, out, = run_step(SIGHT, scan_by.call(nil), commit: submodule)
fail!("a submodule was taken for a file that is kept out: #{out}") unless ok
fail!("a folder that is no repository was accepted") if run_step(SIGHT, scan_by.call(nil)).first

# What BalrogsGate gives out passes its own check.
%w[templates/SECURITY.md .github/SECURITY.md].each do |file|
  policy = File.read(File.join(ROOT, file)).sub("Get-Sybers/REPLACE_WITH_REPOSITORY", "Owner/Repo").sub("Get-Sybers/BalrogsGate/security", "Owner/Repo/security")
  ok, out, = run_step(REPORT, { "SECURITY.md" => policy })
  fail!("#{file}: #{out}") unless ok
end
fail!("the scan to copy is not the scan") unless run_step(SCAN, { ".github/workflows/scorecard.yml" => File.read(File.join(ROOT, "templates/scorecard.yml")) }).first
given = File.read(File.join(ROOT, "templates/scorecard.yml"))
fail!("the scan to copy does not see every file") unless run_step(SIGHT, { ".github/workflows/scorecard.yml" => given }.merge(hidden), commit: plain).first
own, copy = [".github/workflows/scorecard.yml", "templates/scorecard.yml"].map { |file| YAML.safe_load_file(File.join(ROOT, file)) }
modes = [own, copy].map { |scan| scan.dig("jobs", "analysis", "steps").find { |step| step["name"] == "Run analysis" }["with"].delete("file_mode") }
fail!("a caller's scan clones, and BalrogsGate's cannot: its objects are SHA-256") unless modes == %w[archive git]
fail!("BalrogsGate's own scan must be the one it gives out in everything else") unless own == copy

# On a pull request that changes it the scan is tried, and nothing of it reaches the public or the alerts.
scan = YAML.safe_load_file(File.join(ROOT, "templates/scorecard.yml"))
fail!("the scan must be tried on a pull request that changes it") unless scan[true]["pull_request"] == { "paths" => [".github/workflows/scorecard.yml"] }
steps = scan.dig("jobs", "analysis", "steps").to_h { |step| [step["name"], step] }
fail!("a pull request may publish nothing") unless steps.dig("Run analysis", "with", "publish_results") == "${{ github.event_name != 'pull_request' }}" &&
  steps.dig("Upload to code scanning", "if") == "github.event_name != 'pull_request'"

puts "openssf: ok"
