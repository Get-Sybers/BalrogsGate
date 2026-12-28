# No check runs an action from outside Get-Sybers and GitHub. The few workflows that do name it by its commit, and the
# caller guide lists each, because the owner of a repository allows it there by that commit.
ROOT = File.expand_path("../..", __dir__)
def fail!(message) = raise(message)

OUTSIDE = {
  "reusable-release-image.yml" => %w[docker/login-action docker/setup-buildx-action docker/setup-qemu-action sigstore/cosign-installer],
  "scorecard.yml" => %w[ossf/scorecard-action]
}.freeze

files = Dir[File.join(ROOT, ".github/workflows/*.yml"), File.join(ROOT, "templates/**/*.yml")]
fail!("no workflows found") if files.size < 20
files.each do |file|
  used = File.read(file, encoding: "UTF-8").scan(/^\s*(?:- )?uses:\s*["']?([^\s"'#]+)/).flatten.reject { |name| name.match?(%r{\A(\./|actions/|github/|Get-Sybers/)}) }
  used.each { |name| fail!("#{File.basename(file)}: #{name} is not named by its full commit") unless name.match?(/@\h{40}\z/) }
  names = used.map { |name| name.split("@").first }.uniq.sort
  fail!("#{File.basename(file)} runs #{names} from elsewhere, and #{OUTSIDE.fetch(File.basename(file), [])} is what is known") unless names == OUTSIDE.fetch(File.basename(file), [])
end

guide = File.read(File.join(ROOT, "docs/caller-implementation.md"), encoding: "UTF-8")
section = guide[/^### Actions from elsewhere\n(.*?)^### /m, 1] || fail!("the guide does not speak of them")
OUTSIDE.values.flatten.each { |name| fail!("the guide does not list #{name}") unless section.include?("`#{name}`") }
fail!("the guide allows a wildcard: #{guide[/\S*@\*,?/]}") if guide.gsub("never `@*`", "").include?("@*")

puts "outside actions: ok"
