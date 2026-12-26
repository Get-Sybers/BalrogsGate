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

def run_step(name, files, private_: "false", form: "true")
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
    env = { "PATH" => "#{bin}:#{ENV.fetch('PATH')}", "GITHUB_REPOSITORY" => "Owner/Repo", "GITHUB_OUTPUT" => output, "PRIVATE" => private_ }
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

# What BalrogsGate gives out passes its own check.
%w[templates/SECURITY.md .github/SECURITY.md].each do |file|
  policy = File.read(File.join(ROOT, file)).sub("Get-Sybers/REPLACE_WITH_REPOSITORY", "Owner/Repo").sub("Get-Sybers/BalrogsGate/security", "Owner/Repo/security")
  ok, out, = run_step(REPORT, { "SECURITY.md" => policy })
  fail!("#{file}: #{out}") unless ok
end
fail!("the scan to copy is not the scan") unless run_step(SCAN, { ".github/workflows/scorecard.yml" => File.read(File.join(ROOT, "templates/scorecard.yml")) }).first
fail!("BalrogsGate's own scan must be the one it gives out") unless FileUtils.identical?(File.join(ROOT, "templates/scorecard.yml"), File.join(ROOT, ".github/workflows/scorecard.yml"))

# On a pull request that changes it the scan is tried, and nothing of it reaches the public or the alerts.
scan = YAML.safe_load_file(File.join(ROOT, "templates/scorecard.yml"))
fail!("the scan must be tried on a pull request that changes it") unless scan[true]["pull_request"] == { "paths" => [".github/workflows/scorecard.yml"] }
steps = scan.dig("jobs", "analysis", "steps").to_h { |step| [step["name"], step] }
fail!("a pull request may publish nothing") unless steps.dig("Run analysis", "with", "publish_results") == "${{ github.event_name != 'pull_request' }}" &&
  steps.dig("Upload to code scanning", "if") == "github.event_name != 'pull_request'"

puts "openssf: ok"
