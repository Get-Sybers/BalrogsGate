# What the token of a run may do stands in the file, job by job, and what may write runs nothing of the repository's and starts
# no container. GitHub's scan of the code holds a workflow to the first two rules, and this holds the templates to them as well.
require "yaml"

ROOT = File.expand_path("../..", __dir__)

# These write and have the repository's files all the same, each for its reason.
WITH_FILES = {
  "reusable-release.yml deploy-staging" => "it runs the repository's own deploy.sh, with the identity of the environment",
  "reusable-release.yml deploy-production" => "it runs the repository's own deploy.sh, with the identity of the environment",
  "scorecard.yml analysis" => "the scanner reads the repository, and refuses to publish from a workflow of another shape"
}.freeze

# These start a container from an image that they name themselves, by a tag that moves, however firmly the action is pinned.
# It has all of the machine, and with it whatever the job may do.
CONTAINER_ACTION = %r{\A(docker/setup-(buildx|qemu)-action|docker/(build-push|bake)-action|ossf/scorecard-action)@|\Adocker://}.freeze
CONTAINER_COMMAND = /\bdocker (container )?(run|create)\b|\bbuildx (create|bake|build)\b/.freeze
WITH_CONTAINER = { "scorecard.yml analysis" => "the scanner is a container, and it refuses to publish from a workflow of another shape" }.freeze

def container?(job)
  job.key?("container") || job.key?("services") || (job["steps"] || []).any? { |step| step["uses"].to_s.match?(CONTAINER_ACTION) || step["run"].to_s.match?(CONTAINER_COMMAND) }
end

def problems(name, flow)
  found = []
  found << "takes no permission away at the top" unless flow.key?("permissions") && [{}, { "contents" => "none" }].include?(flow["permissions"] || {})
  flow.fetch("jobs").each do |id, job|
    next found << "#{id} says nothing of its permissions, or grants them all" unless job["permissions"].is_a?(Hash)
    writes = job["permissions"].select { |_, right| right == "write" }.keys
    files = (job["steps"] || []).any? { |step| step["uses"].to_s.start_with?("actions/checkout@") }
    found << "#{id} may write #{writes.join(', ')} and has the repository's files" if files && !writes.empty? && !WITH_FILES.key?("#{name} #{id}")
    found << "#{id} may write #{writes.join(', ')} and starts a container" if container?(job) && !writes.empty? && !WITH_CONTAINER.key?("#{name} #{id}")
  end
  found
end

flows = Dir[File.join(ROOT, ".github/workflows/*.yml"), File.join(ROOT, "templates/*.yml")].to_h { |file| [file.delete_prefix("#{ROOT}/"), YAML.safe_load_file(file)] }
  .select { |_, flow| flow.is_a?(Hash) && flow.key?("jobs") }
bad = flows.flat_map { |file, flow| problems(File.basename(file), flow).map { |problem| "#{file}: #{problem}" } }
raise bad.join("\n") unless bad.empty?
gone = (WITH_FILES.keys + WITH_CONTAINER.keys).reject { |key| file, id = key.split; flows.any? { |path, flow| File.basename(path) == file && flow["jobs"].key?(id) } }
raise "an exception for a job that is gone: #{gone}" unless gone.empty?

# The rules themselves.
READS = { "permissions" => { "contents" => "read" }, "steps" => [{ "uses" => "actions/checkout@abc" }] }.freeze
WRITES = { "permissions" => { "issues" => "write" }, "steps" => [{ "run" => "true" }] }.freeze
BUILDS = { "permissions" => { "contents" => "read" }, "steps" => [{ "uses" => "docker/setup-buildx-action@abc" }, { "run" => "docker buildx bake" }] }.freeze
COPIES = { "permissions" => { "packages" => "write" }, "steps" => [{ "run" => "docker buildx imagetools create --tag a b" }] }.freeze
{ {} => { "a" => READS, "b" => WRITES, "c" => BUILDS, "d" => COPIES }, { "contents" => "none" } => { "a" => READS } }.each do |top, jobs|
  raise "good is refused: #{problems('x.yml', { 'permissions' => top, 'jobs' => jobs })}" unless problems("x.yml", { "permissions" => top, "jobs" => jobs }).empty?
end
{ "nothing at the top" => { "jobs" => { "a" => READS } }, "a right at the top" => { "permissions" => { "contents" => "read" }, "jobs" => { "a" => READS } }, "all at the top" => { "permissions" => "write-all", "jobs" => { "a" => READS } },
  "a job that says nothing" => { "permissions" => {}, "jobs" => { "a" => READS.except("permissions") } }, "a job with all" => { "permissions" => {}, "jobs" => { "a" => READS.merge("permissions" => "write-all") } },
  "a job that writes and sets up a builder" => { "permissions" => {}, "jobs" => { "a" => WRITES.merge("steps" => BUILDS["steps"].first(1)) } },
  "a job that writes and runs an image" => { "permissions" => {}, "jobs" => { "a" => WRITES.merge("steps" => [{ "run" => "docker run one" }]) } },
  "a job that writes and lives in an image" => { "permissions" => {}, "jobs" => { "a" => WRITES.merge("container" => "one") } },
  "a job that writes and has the files" => { "permissions" => {}, "jobs" => { "a" => READS.merge("permissions" => { "contents" => "write" }) } } }.each do |what, flow|
  raise "#{what} passed" unless problems("x.yml", flow).size == 1
end
puts "rights: ok"
