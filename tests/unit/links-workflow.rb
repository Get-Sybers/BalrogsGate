# reusable-links.yml: one job opens every external link and may only read; what it found goes to a second one, which writes the
# issue and has none of the repository's files. The steps run here against stand-ins for lychee and gh.
require "fileutils"
require "open3"
require "tmpdir"
require "yaml"

ROOT = File.expand_path("../..", __dir__)
WORKFLOW = YAML.safe_load_file(File.join(ROOT, ".github/workflows/reusable-links.yml"))
LOOK, REPORT = WORKFLOW["jobs"].values_at("links", "report")

def fail!(message) = raise(message)
def step(job, name) = job["steps"].find { |item| item["name"] == name } || fail!("no step #{name}")

fail!("there are two jobs, and each says what it may do") unless WORKFLOW["permissions"] == {} && WORKFLOW["jobs"].size == 2 &&
  LOOK["permissions"] == { "contents" => "read" } && REPORT["permissions"] == { "issues" => "write" }
found = "outputs.exit_code == '2'"
keep, take = step(LOOK, "Keep the report for the issue"), step(REPORT, "Take the report")
fail!("an issue is written for broken links alone, and only if the caller wants one") unless
  REPORT["if"] == "inputs.report && needs.links.#{found}" && keep["if"] == "inputs.report && steps.lychee.#{found}" && LOOK["outputs"] == { "exit_code" => "${{ steps.lychee.outputs.exit_code }}" }
fail!("the report that is kept has to be the one that is taken") unless keep["with"].slice("name", "path") == { "name" => "lychee-report.md", "path" => "lychee-report.md" } &&
  take["with"] == { "name" => "lychee-report.md", "path" => "report" }
fail!("the job that writes runs nothing of the repository's") unless REPORT["steps"].filter_map { |item| item["uses"]&.split("@")&.first } == ["actions/download-artifact"]

def run_step(item, tools, files = {})
  Dir.mktmpdir("links-") do |dir|
    bin = File.join(dir, "bin")
    FileUtils.mkdir_p([bin, File.join(dir, "report")])
    files.each { |name, text| File.write(File.join(dir, name), text) }
    tools.each { |name, body| File.write(File.join(bin, name), "#!/usr/bin/env bash\nprintf '%s\\n' \"$*\" >> #{dir}/calls\n#{body}\n", perm: 0o755) }
    env = { "PATH" => "#{bin}:#{ENV.fetch('PATH')}", "GITHUB_OUTPUT" => File.join(dir, "output"), "GITHUB_STEP_SUMMARY" => File.join(dir, "summary"), "GH_REPO" => "Owner/Repo", "LABEL" => "link-checker" }
    out, status = Open3.capture2e(env, "bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", item["run"], chdir: dir)
    read = ->(name) { File.exist?(File.join(dir, name)) ? File.readlines(File.join(dir, name), chomp: true) : [] }
    { ok: status.success?, out: out, calls: read.call("calls"), output: read.call("output"), summary: read.call("summary") }
  end
end

# Broken links leave the run green and are told; a lychee that fails itself turns it red.
look = ->(code) { run_step(step(LOOK, "Link checker"), { "lychee" => "echo 'one is broken' > lychee-report.md; exit #{code}" }) }
{ 0 => true, 2 => true, 1 => false, 3 => false }.each do |code, good|
  result = look.call(code)
  fail!("lychee ended with #{code}: #{result}") unless result[:ok] == good && result[:output] == ["exit_code=#{code}"] && result[:summary] == ["one is broken"]
end

# One issue holds the report: it is made once, and then brought up to date.
report = ->(number) { run_step(step(REPORT, "Open or update the report issue"), { "gh" => "[[ \"$1 $2\" != 'issue list' ]] || echo '#{number}'" }, { "report/lychee-report.md" => "one is broken\n" }) }
{ "" => "issue create --title Link checker report --label link-checker --body-file report/lychee-report.md",
  "7" => "issue edit 7 --title Link checker report --body-file report/lychee-report.md" }.each do |number, wanted|
  result = report.call(number)
  fail!("the report with #{number.empty? ? 'no issue' : 'an issue'} there: #{result}") unless result[:ok] && result[:calls].last == wanted && result[:calls].grep(/\Aissue (create|edit)/).size == 1
end
puts "links workflow: ok"
