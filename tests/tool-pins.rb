# get_sybers.pull_request.compare_pins: pinned tools are held against their latest releases, and raised on demand.
# The play runs as it is, against stand-ins for GitHub and the Python package index.
require "digest"
require "fileutils"
require "json"
require "open3"
require "socket"
require "tmpdir"
require "yaml"

ROOT = File.expand_path("..", __dir__)
def fail!(message) = raise(message)
DAY = 86_400
at = ->(days) { (Time.now.utc - days * DAY).strftime("%Y-%m-%dT%H:%M:%SZ") }

# Answers from a table and 404 for anything else.
def serve(routes)
  server = TCPServer.new("127.0.0.1", 0)
  thread = Thread.new do
    loop do
      client = server.accept
      path = client.gets.to_s.split[1]
      nil while (line = client.gets) && line != "\r\n"
      body = routes[path]
      text = body.is_a?(String) ? body : JSON.generate(body || { "message" => "Not Found" })
      client.write("HTTP/1.1 #{body ? 200 : 404} Stand-in\r\nContent-Type: application/json\r\nContent-Length: #{text.bytesize}\r\nConnection: close\r\n\r\n#{text}")
      client.close
    end
  end
  yield "http://127.0.0.1:#{server.addr[1]}"
ensure
  thread&.kill
  server&.close
end

# Runs the play on a folder; returns [passed, output, the files afterwards].
def play(dir, routes, raise_: false)
  serve(routes) do |url|
    env = { "ANSIBLE_COLLECTIONS_PATH" => ROOT, "ANSIBLE_COLLECTIONS_SCAN_SYS_PATH" => "false", "ANSIBLE_HOME" => File.join(dir, ".ansible"),
            "ANSIBLE_LOCALHOST_WARNING" => "false", "TMPDIR" => dir, "GITHUB_WORKSPACE" => dir, "GITHUB_API_URL" => url, "GITHUB_SERVER_URL" => url, "CI_GITHUB_TOKEN" => "stand-in",
            "http_proxy" => "", "https_proxy" => "", "no_proxy" => "127.0.0.1" }
    out, err, status = Open3.capture3(env, "ansible-playbook", "-i", File.join(ROOT, "ansible_collections/get_sybers/pull_request/inventory"), "get_sybers.pull_request.compare_pins", "-e", "pull_request_pins_pypi=#{url}", "-e", "pull_request_pins_delay=0",
                                      "-e", "pull_request_pins_raise=#{raise_}", chdir: dir)
    [status.success?, out + err, Dir[File.join(dir, "*.yml")].to_h { |file| [File.basename(file), File.read(file)] }]
  end
end

def in_folder(pins, files, top: { "files" => ["*.yml"] })
  Dir.mktmpdir("tool-pins-") do |dir|
    FileUtils.mkdir_p(File.join(dir, ".github"))
    File.write(File.join(dir, ".github/tool-pins.yml"), YAML.dump(top.merge("pins" => pins)))
    files.each { |name, text| File.write(File.join(dir, name), text) }
    yield dir
  end
end

release = lambda do |tag, days, assets = {}, **more|
  { "tag_name" => tag, "published_at" => at.call(days), "draft" => false, "prerelease" => false, "assets" => assets.map { |name, digest| { "name" => name, "digest" => digest && "sha256:#{digest}" } } }.merge(more.transform_keys(&:to_s))
end
wheel = ->(name, hash, days, **more) { { "filename" => name, "packagetype" => "bdist_wheel", "yanked" => false, "requires_python" => ">=3.8", "upload_time_iso_8601" => at.call(days).sub("Z", ".123456Z"), "digests" => { "sha256" => hash * 64 } }.merge(more.transform_keys(&:to_s)) }
RELEASES = "/repos/%s/releases?per_page=60".freeze
PINS = [{ "version" => "A_VERSION", "checksum" => "A_SHA256", "github" => "o/a", "asset" => "a-{version}.tar.gz" },
        { "version" => "B_VERSION", "github" => "o/b", "tag" => "b-v{version}" },
        { "version" => "C_VERSION", "checksum" => "C_SHA256", "github" => "o/c", "archive" => true },
        { "version" => "P_VERSION", "pypi" => "p", "requirement" => "p==$P_VERSION" },
        { "version" => "Q_VERSION", "pypi" => "q", "python" => "3.12" }].freeze
# Two files, one of them with a quoted and one with a bare version, a comment that looks like a pin, and the lines of a requirement.
ONE = <<~YAML.freeze
  env:
    A_VERSION: "1.9.0"
    A_SHA256: "#{'a' * 64}"
    B_VERSION: 2.0.0
    # A_VERSION: "0.1.0" was the first
    C_VERSION: "3.0.0"
    C_SHA256: "sha256:#{'c' * 64}"
    P_VERSION: "0.5.5"
    Q_VERSION: "5.0"
  run: |
      p==$P_VERSION \\
        --hash=sha256:#{'1' * 64} \\
        --hash=sha256:#{'2' * 64}
    EOF
YAML
TWO = "env:\n  A_VERSION: \"1.9.0\"\n  A_SHA256: \"#{'a' * 64}\"\n".freeze
SOURCE = "the source archive".freeze
ROUTES = {
  # The highest counts, not the youngest: 1.9.9 was released after 1.10.0. 1.11.0 is too young, 2.0.0 a release to come, 3.0.0 a draft, and `nightly` no version.
  RELEASES % "o/a" => [release.call("nightly", 9), release.call("v1.11.0", 3, { "a-1.11.0.tar.gz" => "f" * 64 }), release.call("v1.9.9", 8), release.call("v1.10.0", 20, { "a-1.10.0.tar.gz" => "d" * 64, "a-1.10.0.zip" => "e" * 64 }),
                       release.call("v2.0.0", 30, prerelease: true), release.call("v3.0.0", 30, draft: true), release.call("v1.9.0", 50)],
  RELEASES % "o/b" => [release.call("b-lib-v9.0.0", 9), release.call("b-v2.0.0", 30)],
  RELEASES % "o/c" => [release.call("v3.1.0", 40)], "/o/c/archive/refs/tags/v3.1.0.tar.gz" => SOURCE,
  "/pypi/p/json" => { "releases" => { "0.6.1" => [wheel.call("p-0.6.1-b.whl", "4", 20), wheel.call("p-0.6.1-a.whl", "3", 20), wheel.call("p-0.6.1.tar.gz", "9", 20, packagetype: "sdist"), wheel.call("p-0.6.1-c.whl", "5", 20)],
                                      "0.7.0" => [wheel.call("p-0.7.0-a.whl", "7", 20, yanked: true)], "0.8.0rc1" => [wheel.call("p-0.8.0rc1.whl", "8", 20)], "0.9.0" => [], "0.6.2" => [wheel.call("p-0.6.2.whl", "6", 2)] } },
  "/pypi/q/json" => { "releases" => { "5.0" => [wheel.call("q-5.0.whl", "5", 90)], "6.0" => [wheel.call("q-6.0.whl", "6", 30, requires_python: ">=3.13")] } }
}.freeze

in_folder(PINS, { "one.yml" => ONE, "two.yml" => TWO }) do |dir|
  ok, out, files = play(dir, ROUTES)
  fail!("a pin that is behind passed: #{out}") if ok
  told = ["A_VERSION 1.9.0 -> 1.10.0 of #{at.call(20)[0, 10]}", "C_VERSION 3.0.0 -> 3.1.0", "P_VERSION 0.5.5 -> 0.6.1", "3 of 5 pins behind"]
  told.each { |text| fail!("#{text} was not told: #{out}") unless out.include?(text) }
  fail!("a pin at its latest release was named: #{out}") if out.match?(/[BQ]_VERSION \d\S* ->/)
  fail!("a look changed a file") unless files == { "one.yml" => ONE, "two.yml" => TWO }

  ok, out, files = play(dir, ROUTES, raise_: true)
  fail!("the raise failed: #{out}") unless ok
  want = ONE.sub("A_VERSION: \"1.9.0\"", "A_VERSION: \"1.10.0\"").sub("a" * 64, "d" * 64).sub("3.0.0", "3.1.0").sub("c" * 64, Digest::SHA256.hexdigest(SOURCE)).sub("0.5.5", "0.6.1")
            .sub("--hash=sha256:#{'1' * 64} \\\n      --hash=sha256:#{'2' * 64}\n", "--hash=sha256:#{'3' * 64} \\\n      --hash=sha256:#{'4' * 64} \\\n      --hash=sha256:#{'5' * 64}\n")
  fail!("the raise wrote something else:\n#{files['one.yml']}\ninstead of\n#{want}") unless files["one.yml"] == want
  fail!("the second file was not raised: #{files['two.yml']}") unless files["two.yml"] == "env:\n  A_VERSION: \"1.10.0\"\n  A_SHA256: \"#{'d' * 64}\"\n"

  ok, out, again = play(dir, ROUTES)
  fail!("after the raise nothing is behind: #{out}") unless ok && out.include?("none is behind") && again == files
end

# What cannot be known is no pin at its latest release.
a = PINS.first
A = "env:\n  A_VERSION: \"1.9.0\"\n  A_SHA256: \"#{'a' * 64}\"\n".freeze
{ "GitHub does not answer" => [[a], A, {}, "GitHub did not list the releases of o/a"],
  "no release that counts" => [[a], A, { RELEASES % "o/a" => [release.call("v9.0.0", 1), release.call("latest", 90)] }, "None of the newest 60 releases of o/a is a plain version"],
  "the file has another name now" => [[a], A, { RELEASES % "o/a" => [release.call("v2.0.0", 30, { "a-2.0.0-linux.tar.gz" => "d" * 64 })] }, "has no file a-2.0.0.tar.gz with a SHA-256 checksum"],
  "a file without a checksum" => [[a], A, { RELEASES % "o/a" => [release.call("v2.0.0", 30, { "a-2.0.0.tar.gz" => nil })] }, "has no file a-2.0.0.tar.gz with a SHA-256 checksum"],
  "two versions of one tool" => [[a], A + "more:\n  A_VERSION: \"1.8.0\"\n", ROUTES, "is pinned as 1.9.0, 1.8.0"],
  "a pin that is nowhere" => [[a.merge("version" => "Z_VERSION")], A, ROUTES, "Z_VERSION has to be pinned in one version everywhere"],
  "a checksum that is nowhere" => [[a.merge("checksum" => "Z_SHA256")], A, ROUTES, "with 0 checksum(s)"],
  "two sources" => [[a.merge("pypi" => "a")], A, ROUTES, "either `github` or `pypi`"],
  "a checksum of nothing" => [[a.except("asset")], A, ROUTES, "it needs the `asset` that has this checksum"] }.map do |what, (pins, text, routes, message)|
  Thread.new do
    in_folder(pins, { "one.yml" => text }) do |dir|
      ok, out, files = play(dir, routes, raise_: true)
      fail!("#{what}: accepted, or refused for another reason: #{out}") if ok || !out.gsub(/\s+/, " ").include?(message)
      fail!("#{what}: a file was changed all the same") unless files["one.yml"] == text
    end
  end
end.each(&:join)

# BalrogsGate's own list is complete, and names each file as the workflow downloads it.
list = YAML.safe_load_file(File.join(ROOT, ".github/tool-pins.yml"))
fail!("the list must read every reusable workflow") unless list["files"] == [".github/workflows/*.yml"]
text = Dir[File.join(ROOT, ".github/workflows/*.yml")].map { |file| File.read(file) }.join
pinned = text.scan(/^\s+([A-Z_]+_VERSION): "\d/).flatten.uniq.sort
listed = list["pins"].map { |pin| pin["version"] }.sort
fail!("pinned and not listed: #{pinned - listed}; listed and not pinned: #{listed - pinned}") unless pinned == listed
list["pins"].each do |pin|
  next unless pin["asset"]
  name = pin["version"]
  file = ["$#{name}", "${#{name}}"].map { |use| pin["asset"].gsub("{version}", use) }
  fail!("#{name}: no workflow downloads #{pin['asset']}") unless file.any? { |use| text.include?(use) }
end

tools = YAML.safe_load_file(File.join(ROOT, ".github/workflows/tools.yml"))
events = tools["on"] || tools[true]
fail!("the tools must be looked at every week, by hand, and when the look itself changes") unless events["schedule"].to_a.size == 1 && events.key?("workflow_dispatch") &&
  events.dig("pull_request", "paths").to_a.include?(".github/tool-pins.yml")
job = tools.dig("jobs", "latest")
fail!("the look may read and nothing more") unless tools["permissions"] == { "contents" => "none" } && job["permissions"] == { "contents" => "read" } && !job["steps"].last["run"].include?("pull_request_pins_raise")

puts "tool pins: ok"
