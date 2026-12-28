# Writes the lists of the role pre_commit_environments: to each ansible-core every package of an environment of tox-ansible,
# and every package that ansible-test installs by itself, all with their checksums. The weekly update runs it. It needs uv,
# curl and Python 3, and takes nothing younger than seven days.
require "digest"
require "json"
require "open3"
require "time"
require "tmpdir"

ROOT = File.expand_path("../..", __dir__)
FILES = File.join(ROOT, "ansible_collections/get_sybers/pre_commit/roles/pre_commit_environments/files")
# The oldest Python that each one runs on.
CORES = { "2.19" => "3.11", "2.20" => "3.12", "2.21" => "3.12" }.freeze
# What tox-ansible asks for, and what the tests of a collection are written with.
TOOLS = %w[ansible-compat coverage molecule pytest pytest-ansible pytest-cov pytest-xdist tox-ansible].freeze
# From 51 on it deprecates DSA, which ansible-core imports.
LIMITS = ["cryptography<51"].freeze
HEAD = "# Written by .github/scripts/environments.rb; do not edit."
INSTALLER = "https://raw.githubusercontent.com/pypa/get-pip/%s/public/get-pip.py"
UV = ENV.fetch("UV", "uv")

def run(*command, input: nil)
  out, status = Open3.capture2(*command, stdin_data: input.to_s)
  raise "#{command.first(4).join(' ')} failed" unless status.success?

  out
end

def compile(wanted, python, *options)
  ripe = { "UV_EXCLUDE_NEWER" => (Time.now.utc - (7 * 86_400)).strftime("%Y-%m-%dT00:00:00Z"), "UV_NO_CONFIG" => "1" }
  run(ripe, UV, "pip", "compile", "--quiet", "--universal", "--generate-hashes", "--no-header", "--no-annotate",
      "--only-binary", ":all:", "--python-version", python, *options, "-", input: "#{wanted.join("\n")}\n")
end

# The folder of the wheel of a release, held to the checksum that is in the list.
def wheel(version, list, folder)
  file = JSON.parse(run("curl", "-fsSL", "--retry", "5", "https://pypi.org/pypi/ansible-core/#{version}/json"))["urls"].find { |entry| entry["packagetype"] == "bdist_wheel" }
  raise "the list has another ansible-core #{version}" unless list.include?("sha256:#{file['digests']['sha256']}")

  path = File.join(folder, "#{version}.whl")
  run("curl", "-fsSL", "--retry", "5", "-o", path, file["url"])
  raise "ansible-core #{version} is not what its checksum says" unless Digest::SHA256.file(path).hexdigest == file["digests"]["sha256"]

  run("python3", "-I", "-m", "zipfile", "-e", path, folder)
  File.join(folder, "ansible_test")
end

Dir.mktmpdir do |temp|
  CORES.each do |core, python|
    list = compile(TOOLS + LIMITS + ["ansible-core==#{core}.*"], python)
    version = list[/^ansible-core==(\S+)/, 1]
    Dir.mkdir(folder = File.join(temp, core))
    tests = wheel(version, list, folder)
    own = Dir[File.join(tests, "_data/requirements/sanity.*.txt")].sort.flat_map { |file| File.readlines(file, chomp: true) }.grep(/\A\w/)
    pip = File.read(File.join(tests, "_internal/python_requirements.py"))[/def get_venv_packages.*?pip='([\d.]+)'/m, 1]
    twice = own.map(&:downcase).uniq.group_by { |line| line[/\A[\w.-]+/] }.reject { |_, lines| lines.size == 1 }
    raise "ansible-test of #{version} asks for two versions of #{twice.keys}" unless twice.empty?

    installer = Digest::SHA256.hexdigest(run("curl", "-fsSL", "--retry", "5", format(INSTALLER, pip)))

    File.write(File.join(FILES, "#{core}.txt"), "#{HEAD}\n#{list}")
    File.write(File.join(FILES, "#{core}-sanity.txt"), "#{HEAD}\n# get-pip.py #{pip} sha256:#{installer}\n#{compile(own.uniq + ["pip==#{pip}"], python, '--no-deps')}")
    puts "ansible-core #{version}: #{list.scan(/^\S+==/).size} packages, and #{own.uniq.size + 1} of ansible-test"
  end
end
