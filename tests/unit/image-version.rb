# reusable-image-version.yml: a pull request that changes a Dockerfile which holds its image's
# version has to raise it. The step runs here in real repositories, on a merge commit as GitHub makes it.
require "fileutils"
require "open3"
require "tmpdir"
require "yaml"

ROOT = File.expand_path("../..", __dir__)
WORKFLOW = YAML.safe_load_file(File.join(ROOT, ".github/workflows/reusable-image-version.yml"))
JOB = WORKFLOW.dig("jobs", "version")
STEP = JOB.fetch("steps").find { |step| step["name"] == "Hold every Dockerfile to its version" }

def fail!(message) = raise(message)

fail!("the check must only read contents") unless WORKFLOW["permissions"] == { "contents" => "none" } && JOB["permissions"] == { "contents" => "read" }
fail!("an input must reach the script through env") if STEP["run"].include?("${{")
fail!("the merge commit's base must be fetched") unless JOB.fetch("steps").first.dig("with", "fetch-depth") == 2

# Commits `base`, then the pull request's files on a branch, and checks the merge commit out.
# A nil body removes the file. `moved` lands on the base branch after the pull request was started.
def judge(base, change, event: "pull_request", arg: "RELEASE", moved: {}, shallow: false)
  Dir.mktmpdir("image-version-") do |dir|
    repo = File.join(dir, "repo")
    git = ->(*args) { system("git", "-C", repo, "-c", "user.name=t", "-c", "user.email=t@example.invalid", *args, out: File::NULL, err: File::NULL, exception: true) }
    write = lambda do |files, message|
      files.each do |path, text|
        full = File.join(repo, path)
        next FileUtils.rm(full) if text.nil?
        FileUtils.mkdir_p(File.dirname(full))
        File.write(full, text)
      end
      git.call("add", "-A")
      git.call("commit", "--allow-empty", "-qm", message)
    end
    system("git", "init", "-q", "-b", "main", repo, exception: true)
    write.call(base, "base")
    git.call("checkout", "-qb", "topic")
    write.call(change, "change")
    git.call("checkout", "-q", "main")
    write.call(moved, "moved")
    git.call("merge", "-q", "--no-ff", "-m", "merge", "topic")
    if shallow
      clone = File.join(dir, "clone")
      system("git", "clone", "-q", "--depth", "1", "file://#{repo}", clone, exception: true)
      repo = clone
    end
    env = { "EVENT" => event, "VERSION_ARG" => arg, "RUNNER_TEMP" => dir }
    out, err, status = Open3.capture3(env, "bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", STEP["run"], chdir: repo)
    [status.success?, out + err]
  end
end

def image(version, extra = "") = "# syntax=docker/dockerfile:1\nARG RELEASE=#{version}\nFROM scratch\n#{extra}ARG RELEASE\n"
BASE = { "a/Dockerfile" => image("v1.2.9"), "b/Dockerfile" => image("v0.4.0"), "ci/runner.Dockerfile" => "FROM scratch\n", "README.md" => "# R\n" }.freeze

{
  "nothing about an image" => { "README.md" => "# Read\n" },
  "a raised patch, numerically and not by its letters" => { "a/Dockerfile" => image("v1.2.10", "COPY a /\n") },
  "a raised major" => { "a/Dockerfile" => image("v2.0.0") },
  "both raised" => { "a/Dockerfile" => image("v1.3.0"), "b/Dockerfile" => image("v0.4.1") },
  "a new image" => { "c/Dockerfile" => image("v0.1.0") },
  "an image that is gone" => { "b/Dockerfile" => nil },
  "a Dockerfile without a version" => { "ci/runner.Dockerfile" => "FROM scratch\nCOPY x /\n" },
  "stand-ins whose version is handed in" => { "tests/one/Dockerfile" => image('""'), "tests/two/Dockerfile" => image("''"), "tests/three/Dockerfile" => image("") }
}.each do |name, change|
  ok, out = judge(BASE, change)
  fail!("#{name} was rejected:\n#{out}") unless ok
end
{
  "a changed image that kept its version" => [{ "a/Dockerfile" => image("v1.2.9", "COPY a /\n") }, "file=a/Dockerfile,title=Image version::This Dockerfile changed and RELEASE stayed v1.2.9."],
  "a version that went back" => [{ "a/Dockerfile" => image("v1.2.8") }, "RELEASE went backwards, from v1.2.9 to v1.2.8."],
  "a version that is none" => [{ "a/Dockerfile" => image("1.3.0") }, "RELEASE has to read vX.Y.Z."],
  "an image that lost its version" => [{ "a/Dockerfile" => "FROM scratch\n" }, "no longer does."],
  "an image whose version was emptied" => [{ "a/Dockerfile" => image('""') }, "no longer does."],
  "a version in quotes" => [{ "a/Dockerfile" => image('"v1.3.0"') }, "RELEASE has to read vX.Y.Z."],
  "a new image without a proper version" => [{ "c/Dockerfile" => image("latest") }, "file=c/Dockerfile"],
  "one raised, one not" => [{ "a/Dockerfile" => image("v1.3.0"), "b/Dockerfile" => image("v0.4.0", "COPY b /\n") }, "file=b/Dockerfile"]
}.each do |name, (change, message)|
  ok, out = judge(BASE, change)
  fail!("#{name} was accepted:\n#{out}") if ok
  fail!("#{name} must be named:\n#{out}") unless out.include?("::error ") && out.include?(message)
end
# The pull request is judged against the base as it is now: another image raised there meanwhile is no change of this one.
ok, out = judge(BASE, { "a/Dockerfile" => image("v1.3.0") }, moved: { "b/Dockerfile" => image("v0.5.0") })
fail!("an image raised on the base branch was held against the pull request:\n#{out}") unless ok
# Other events hold the form alone.
ok, out = judge(BASE, { "a/Dockerfile" => image("v1.2.9", "COPY a /\n") }, event: "push")
fail!("a push was compared:\n#{out}") unless ok
ok, = judge(BASE, { "a/Dockerfile" => image("nightly") }, event: "schedule")
fail!("a malformed version passed on a schedule") if ok
# It fails closed: without the base, without any image, and on a malformed argument name.
ok, out = judge(BASE, { "a/Dockerfile" => image("v1.2.9", "COPY a /\n") }, shallow: true)
fail!("a comparison that could not be made passed:\n#{out}") if ok
ok, out = judge({ "README.md" => "# R\n" }, { "README.md" => "# Read\n" })
fail!("a repository without such an image passed") if ok || !out.include?("nothing this check could hold")
ok, = judge(BASE, {}, arg: "RELEASE=v1.2.9$(id)")
fail!("a malformed argument name passed") if ok
# A hostile directory name is data, never a workflow command.
ok, out = judge(BASE, { "x\n::add-mask::a,b:c%/Dockerfile" => image("latest") })
fail!("a malformed version under a hostile name passed") if ok
fail!("a file name became a workflow command:\n#{out}") if out.lines.any? { |line| line.start_with?("::add-mask") } || !out.include?("file=x%0A%3A%3Aadd-mask%3A%3Aa%2Cb%3Ac%25/Dockerfile,title")

puts "image version: ok"
