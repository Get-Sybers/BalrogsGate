# The tests run the steps of the workflows with the tools of GitHub's runner: on it with its own, and anywhere else with what
# the play install_tools has got, in front of whatever the machine has. .github/scripts/tests.sh runs here against stand-ins.
require "fileutils"
require "open3"
require "tmpdir"
require "yaml"

ROOT = File.expand_path("../..", __dir__)
def fail!(message) = raise(message)

Dir.mktmpdir("runner-tools-") do |dir|
  %w[bin tests/lint tests/unit tests/integration .cache/tools/bin].each { |folder| FileUtils.mkdir_p(File.join(dir, folder)) }
  tool = ->(path, body) { File.write(File.join(dir, path), "#!/usr/bin/env bash\n#{body}\n", perm: 0o755) }
  tool.call("bin/ansible-playbook", "echo \"play $*\" >> #{dir}/calls")
  tool.call("bin/ruby", "echo \"$1 with $(yq --version)\" >> #{dir}/calls; [[ $1 != *bad* ]]")
  tool.call("bin/jq", "echo jq-1.7")
  tool.call("bin/yq", "echo the machine")
  tool.call(".cache/tools/bin/yq", "echo the runner")
  %w[tests/lint/a.rb tests/unit/a.rb tests/integration/a.rb].each { |file| File.write(File.join(dir, file), "") }
  run = lambda do |stage, image = nil|
    FileUtils.rm_f(File.join(dir, "calls"))
    env = { "PATH" => "#{dir}/bin:#{ENV.fetch('PATH')}", "ImageVersion" => image }
    out, status = Open3.capture2e(env, "bash", File.join(ROOT, ".github/scripts/tests.sh"), stage, chdir: dir)
    [status.success?, out, File.readlines(File.join(dir, "calls"), chomp: true)]
  end
  play = "play get_sybers.pre_commit.install_tools"
  %w[unit integration].each do |stage|
    ok, out, calls = run.call(stage)
    fail!("#{stage}, on a machine of its own: #{calls}: #{out}") unless ok && calls == [play, "tests/#{stage}/a.rb with the runner"] && out.include?("== with jq-1.7 and the runner")
    ok, out, calls = run.call(stage, "20261129.29.1")
    fail!("#{stage}, on the runner, whose own tools count: #{calls}: #{out}") unless ok && calls == ["tests/#{stage}/a.rb with the machine"] && out.include?("== with jq-1.7 and the machine")
  end
  ok, _, calls = run.call("lint")
  fail!("lint runs no step, so it needs none of them: #{calls}") unless ok && calls == ["tests/lint/a.rb with the machine"]
  # Every test reports, and one that fails fails the stage. Without the tools of the runner none of them says anything.
  File.write(File.join(dir, "tests/unit/bad.rb"), "")
  ok, _, calls = run.call("unit")
  fail!("a test that failed: #{calls}") unless !ok && calls.size == 3
  tool.call("bin/ansible-playbook", "exit 2")
  ok, out, = run.call("unit") rescue [false, "", []]
  fail!("the tests went on without the tools: #{out}") if ok || out.include?("== tests/")
end

# The list that is read is the one of the runner that the workflows ask for, and Git leaves the tools alone.
wanted = YAML.safe_load_file(File.join(ROOT, "ansible_collections/get_sybers/pre_commit/roles/pre_commit_tools/defaults/main.yml"))["pre_commit_tools_runner"]
labels = Dir[File.join(ROOT, "{.github/workflows,templates}/*.yml")].flat_map { |file| File.read(file, encoding: "UTF-8").scan(/^\s+runs-on: ([a-z][\w.-]*)$/).flatten }.uniq
fail!("the tools are those of #{wanted}, and the jobs run on #{labels}") unless labels == [wanted]
folder = YAML.safe_load_file(File.join(ROOT, "inventory/group_vars/all/pre_commit_tools.yml"))["pre_commit_tools_folder"]
fail!("tests.sh looks for the tools elsewhere than #{folder}") unless folder == "{{ inventory_dir | dirname }}/.cache/tools" && File.readlines(File.join(ROOT, ".gitignore"), chomp: true).include?(".cache/")
puts "runner tools: ok"
