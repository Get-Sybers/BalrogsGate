# The start of the test cases (.github/workflows/cases.yml): who gets the token, and what is done with it.
require "json"
require "open3"
require "tmpdir"
require "yaml"

ROOT = File.expand_path("..", __dir__)
FLOW = YAML.safe_load_file(File.join(ROOT, ".github/workflows/cases.yml"))
TOKEN = "BALROGSGATE_STARTS_FURNACE_CASES"
def fail!(message) = raise(message)

start = FLOW.dig("jobs", "start")
holders = Dir[File.join(ROOT, "{.github/workflows,templates}/**/*.yml")].select { |file| File.read(file).include?("secrets.#{TOKEN}") }
fail!("the token is named in #{holders}") unless holders.map { |file| File.basename(file) } == ["cases.yml"]
fail!("another job is given the token") if FLOW["jobs"].except("start").to_s.include?(TOKEN)
fail!("the token has to come from the environment, which lets in release tags alone") unless start["environment"] == "furnace-cases"
fail!("the job with the token runs an action or a checkout") if start["steps"].any? { |step| step.key?("uses") }
fail!("a pull request must not reach the token") unless start["if"] == "${{ github.event_name != 'pull_request' }}"
fail!("it starts at a set time") if FLOW[true].key?("schedule")
fail!("a release has to start it") unless FLOW.dig(true, "release", "types") == ["published"]

# The step itself, with a stand-in for gh that keeps what it was asked.
Dir.mktmpdir("cases-") do |dir|
  File.write(File.join(dir, "gh"), "#!/usr/bin/env bash\nprintf '%s\\n' \"$@\" > asked\necho https://example.invalid/run\n")
  File.chmod(0o755, File.join(dir, "gh"))
  run = lambda do |token|
    env = { "PATH" => "#{dir}:#{ENV.fetch('PATH')}", "GH_TOKEN" => token, "RELEASE" => "v1.2.3", "GITHUB_STEP_SUMMARY" => File.join(dir, "summary") }
    out, status = Open3.capture2e(env, "bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", start["steps"].first["run"], chdir: dir)
    [status.success?, out]
  end
  ok, out = run.call("")
  fail!("without a token it has to fail and say so: #{out}") if ok || !out.include?("cannot be started from here") || File.exist?(File.join(dir, "asked"))
  ok, out = run.call("made-up")
  asked = File.read(File.join(dir, "asked"))
  fail!("the start: #{out}") unless ok && out == "The cases for v1.2.3: https://example.invalid/run\n" && !out.include?("made-up")
  fail!("it has to start cases.yml of BalrogsFurnace on main, for the release: #{asked}") unless
    asked.include?("repos/Get-Sybers/BalrogsFurnace/actions/workflows/cases.yml/dispatches") && asked.include?("ref=main") && asked.include?("inputs[release]=v1.2.3")
  fail!("the token is in the arguments of a command") if asked.include?("made-up")
end
puts "cases workflow: ok"
