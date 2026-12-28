# The check of a pull request's title reads the title as it is now. The event of a run keeps the one that it was started with, and
# a run that is started again would go on to refuse a title that has been put right.
require "open3"
require "tmpdir"
require "yaml"

ROOT = File.expand_path("../..", __dir__)
STEP = YAML.safe_load_file(File.join(ROOT, ".github/workflows/reusable-lint.yml")).dig("jobs", "pr-title", "steps").find { |step| step["name"] == "Conventional Commit title" }

# `now` is what GitHub answers, and nil where the token may not ask; `event` is what the run was started with.
def judge(now, event)
  Dir.mktmpdir("title-") do |dir|
    answer = now ? "[[ \"$*\" == 'api repos/Owner/Repo/pulls/7 --jq .title' ]] || exit 1\nprintf '%s\\n' \"$NOW\"" : "echo '{\"message\": \"Not Found\"}'\nexit 1"
    File.write(File.join(dir, "gh"), "#!/usr/bin/env bash\n#{answer}\n", perm: 0o755)
    env = { "PATH" => "#{dir}:#{ENV.fetch('PATH')}", "NOW" => now, "TITLE" => event, "NUMBER" => "7", "GITHUB_REPOSITORY" => "Owner/Repo" }
    out, status = Open3.capture2e(env, "bash", "--noprofile", "--norc", "-eo", "pipefail", "-c", STEP["run"])
    [status.success?, out]
  end
end

{ ["feat: a new gate", "wrong"] => true, ["wrong", "feat: a new gate"] => false, [nil, "fix(gate)!: it holds"] => true, [nil, "wrong"] => false,
  ["feat:no space", "feat: x"] => false, ["Feat: a capital", "feat: x"] => false, ["feat(a b): a space", "feat: x"] => false, ["ci(gate/x_1.2): it runs", ""] => true }.each do |(now, event), good|
  passed, out = judge(now, event)
  raise "now #{now.inspect}, at the start #{event.inspect}: passed: #{passed}: #{out}" unless passed == good
  raise "it has to say which title it has read: #{out}" unless out.include?(now ? "as it is now" : "when the run was started")
  raise "what is wrong has to be told: #{out}" unless good || out.include?("::error::PR title is not")
end
# A title is somebody else's text: it is compared, and never printed where GitHub would take it for a command.
_, out = judge("::add-mask::x", "feat: x")
raise "a title passed for a command: #{out}" if out.lines.any? { |line| line.start_with?("::add-mask") }
puts "title: ok"
