# The stages of a change and their boundaries. Each asks one question, starts once the one in front of it has passed, finds by
# itself what it has to do, and shows every check as Stage / technology / task. A check stands in one stage alone.
require "json"
require "yaml"

Encoding.default_external = Encoding::UTF_8
ROOT = File.expand_path("../..", __dir__)
FLOWS = ".github/workflows".freeze
def fail!(message) = raise(message)
def load(path) = YAML.safe_load_file(File.join(ROOT, path))
def on(flow) = (flow["on"] || flow[true]).then { |given| given.is_a?(Hash) ? given : Array(given).to_h { |event| [event, nil] } }
def needs(job) = Array(job["needs"])

STAGES = %w[screen lint build unit vuln integration].freeze
GATES = STAGES.to_h { |stage| [stage, load("#{FLOWS}/reusable-gate-#{stage}.yml")] }.freeze
there = Dir[File.join(ROOT, FLOWS, "reusable-gate-*.yml")].map { |file| File.basename(file, ".yml").delete_prefix("reusable-gate-") }
fail!("the gates are #{there.sort}, and the stages #{STAGES}") unless there.sort == STAGES.sort

# What CodeQL finds is told to GitHub as well, by a job that has none of the files. No other stage may write anything.
READS = { "contents" => "read" }.freeze
REPORTS = { "vuln-own" => READS.merge("security-events" => "write") }.freeze

# ---- the order: the same in the file that every repository copies and in BalrogsGate's own
def chain!(where, jobs, uses)
  stages = jobs.except("all_green")
  stages.each do |id, job|
    stage = id.delete_suffix("-own")
    fail!("#{where}: #{id} is no stage") unless STAGES.include?(stage)
    before = STAGES[0...STAGES.index(stage)].last
    wanted = stages.keys.select { |name| name.delete_suffix("-own") == before }
    fail!("#{where}: #{id} waits for the stage in front of it, #{wanted}, and not for #{needs(job)}") unless needs(job) == wanted
    fail!("#{where}: #{id} is shown as #{job['name']}") unless job["name"] == stage.capitalize
    fail!("#{where}: #{id} has a condition of its own, or no call") unless (job.keys - %w[name needs uses permissions with]).empty? && job["permissions"] == REPORTS.fetch(id, READS)
    fail!("#{where}: #{id} calls #{job['uses']}") unless id.end_with?("-own") || job["uses"] == uses.call(stage)
  end
  fail!("#{where}: a stage is missing: #{STAGES - stages.keys}") unless (STAGES - stages.keys).empty?
  green = jobs.fetch("all_green")
  fail!("#{where}: all_green waits for every job, always, and holds no permission") unless needs(green) == stages.keys && green["if"] == "${{ always() }}" && green["name"] == "all_green" && green["permissions"] == { "contents" => "none" }
end
TEMPLATE = load("templates/ci.yml")
OWN = load("#{FLOWS}/ci.yml")
chain!("templates/ci.yml", TEMPLATE["jobs"], ->(stage) { "Get-Sybers/BalrogsGate/#{FLOWS}/reusable-gate-#{stage}.yml@REPLACE_WITH_BALROGSGATE_VERSION" })
chain!("ci.yml", OWN["jobs"], ->(stage) { "./#{FLOWS}/reusable-gate-#{stage}.yml" })
fail!("templates/ci.yml: it names nothing of a repository") if TEMPLATE["jobs"].values.any? { |job| job.key?("with") }

# ---- each gate: one job that finds, and one to each thing that it has found
GATES.each do |stage, gate|
  jobs = gate.fetch("jobs")
  fail!("#{stage}: it can be called and has no other trigger") unless on(gate).keys == ["workflow_call"]
  fail!("#{stage}: a gate calls no other workflow") if jobs.values.any? { |job| job.key?("uses") }
  fail!("#{stage}: a gate may read and nothing more") unless jobs.values.all? { |job| job["permissions"] == { "contents" => "read" } } && [{}, { "contents" => "none" }].include?(gate["permissions"])
  if stage == "screen"
    fail!("screen: it is one job, for the repository as a whole: #{jobs.keys}") unless jobs.keys == ["screen"] && jobs.dig("screen", "name") == "Repository / secrets and policy"
    next
  end
  fail!("#{stage}: its jobs are #{jobs.keys}") unless jobs.keys == ["find", stage]
  find, work = jobs.values
  fail!("#{stage}: what finds is shown as #{find['name']}") unless find["name"] == "Repository / what is here" && find.dig("outputs", "jobs").match?(/\A\$\{\{ steps\.\w+\.outputs\.jobs \}\}\z/)
  fail!("#{stage}: a check is shown as technology / task") unless work["name"] == "${{ matrix.technology }} / ${{ matrix.task }}"
  fail!("#{stage}: it does everything that was found, whatever fails, and has no condition of its own") unless
    needs(work) == ["find"] && !work.key?("if") && work["strategy"] == { "fail-fast" => false, "matrix" => { "include" => "${{ fromJSON(needs.find.outputs.jobs) }}" } }
  # A step is for one technology, and says which.
  next if stage == "lint"
  loose = work["steps"].reject { |step| step["if"].to_s.match?(/matrix\.(?:technology|how|first)\b/) }.map { |step| step["name"] }
  fail!("#{stage}: these steps do not say for which technology they are: #{loose}") unless loose.empty?
end

# ---- the boundaries: what a command asks says in which stage it stands
# Where a command begins: at the start of a line, or behind what may stand in front of one.
AT = /(?:^|[|&;({]|\b(?:if|then|do|!))\s*(?:[A-Z_]+=\S* )*/
QUESTIONS = {
  "lint" => /#{AT}(?:golangci-lint|gofmt|go vet|go mod tidy|hadolint|ansible-lint|antsibull-changelog|shellcheck|shfmt|yamllint|markdownlint-cli2|actionlint|zizmor)\b|check_pins|scope sanity\b/,
  "build" => /#{AT}(?:go build|go generate|docker buildx bake(?!.*--print)|ansible-galaxy collection build)\b/,
  "unit" => /#{AT}(?:go test|bats) |scope unit\b/,
  "vuln" => /#{AT}(?:govulncheck|trivy image) /,
  "integration" => /#{AT}(?:molecule test|bash "\$script")|scope integration\b/
}.freeze
commands = lambda do |gate|
  gate["jobs"].values.flat_map { |job| job["steps"] }.flat_map { |step| step["run"].to_s.gsub("\\\n", " ").lines.grep_v(/^\s*(?:#|echo )/).map { |line| [step["name"], line.strip] } }
end
GATES.each do |stage, gate|
  asked = commands.call(gate)
  QUESTIONS.each do |other, pattern|
    hits = asked.select { |_, line| line.match?(pattern) }
    # The gate Lint runs its linters in roles, which tests/lint/gates.rb holds to their tables.
    fail!("#{stage}: nothing here asks the question of this stage") if other == stage && hits.empty? && stage != "lint"
    fail!("#{stage}: this belongs to #{other}: #{hits.first.join(': ')}") if other != stage && hits.any?
  end
end
# Nothing that one stage has made is made again: an image is built in Build, and the others take that one.
takes = GATES.slice("vuln", "integration").transform_values { |gate| gate["jobs"].values.last["steps"].map { |step| step["name"] } }
fail!("an image is taken up from Build: #{takes}") unless takes.values.all? { |steps| steps.index("Take the image that Build has made")&.succ == steps.index("Load it") && steps.include?("Load it") }

# ---- what is found, is found in the same way in every stage
def part(name, from, to) = File.read(File.join(ROOT, FLOWS, name)).then { |text| text.include?(from) ? text[text.index(from)..][/\A.*?#{Regexp.escape(to)}\n/m] : nil }
{ "folders" => ["          folders() {\n", "\n          }", %w[reusable-gate-build.yml reusable-gate-unit.yml reusable-gate-vuln.yml reusable-gate-integration.yml reusable-fuzz.yml]],
  "collections" => ["          collections() {\n", "\n          }", %w[reusable-gate-build.yml reusable-gate-unit.yml reusable-gate-integration.yml]] }.each do |what, (from, to, files)|
  texts = files.to_h { |file| [file, part(file, from, to) || fail!("#{file} has no #{what}()")] }
  fail!("#{what}() is another one in #{texts.reject { |_, text| text == texts.values.first }.keys}") unless texts.values.uniq.size == 1
end
# Test data and other people's code are left out by the finder of the gate Lint as well.
elsewhere = load("ansible_collections/get_sybers/pre_commit/roles/pre_commit_find/vars/main.yml")["pre_commit_find_elsewhere"]
%w[build unit vuln integration].each { |stage| fail!("#{stage}: it leaves out something else than the gate Lint: #{elsewhere}") unless File.read(File.join(ROOT, FLOWS, "reusable-gate-#{stage}.yml")).include?(elsewhere) }

# ---- when: a change runs the stages and nothing beside them, a merge runs nothing, and a release starts by hand
own = Dir[File.join(ROOT, FLOWS, "*.yml")].to_h { |file| [File.basename(file), YAML.safe_load_file(file)] }
started = own.reject { |_, flow| on(flow).keys == ["workflow_call"] }
fail!("ci.yml starts on #{on(OWN).keys}") unless on(OWN).keys.sort == %w[pull_request workflow_call workflow_dispatch] && on(OWN)["pull_request"] == { "branches" => ["main"] }
fail!("templates/ci.yml starts on #{on(TEMPLATE)}") unless on(TEMPLATE) == { "pull_request" => { "branches" => ["main"] }, "workflow_dispatch" => nil, "workflow_call" => nil }
started.except("ci.yml").each { |file, flow| fail!("#{file} starts on a pull request, a push or a merge queue") if on(flow).keys.intersect?(%w[pull_request pull_request_target push merge_group]) }
fail!("release.yml starts on #{on(own['release.yml']).keys}") unless on(own["release.yml"]).keys == ["workflow_dispatch"]
strict = JSON.parse(File.read(File.join(ROOT, ".github/rulesets/main.json")))["rules"].find { |rule| rule["type"] == "required_status_checks" }["parameters"]
fail!("main takes a branch that is not up to date, and nothing runs after a merge") unless strict["strict_required_status_checks_policy"] == true && strict["required_status_checks"].map { |check| check["context"] } == ["all_green"]
# New vulnerabilities become known while the code stands still.
{ "#{FLOWS}/vuln.yml" => "./#{FLOWS}/%s.yml", "templates/vuln.yml" => "Get-Sybers/BalrogsGate/#{FLOWS}/%s.yml@REPLACE_WITH_BALROGSGATE_VERSION" }.each do |file, uses|
  flow = load(file)
  fail!("#{file}: Build and then Vuln, on a schedule and by hand") unless on(flow).keys == %w[schedule workflow_dispatch] && flow["jobs"].transform_values { |job| [job["name"], needs(job), job["uses"]] } ==
    { "build" => ["Build", [], format(uses, "reusable-gate-build")], "vuln" => ["Vuln", ["build"], format(uses, "reusable-gate-vuln")] }
end

# ---- the release: every stage below it first, then what only a release needs, and only then it is published
release = own["release.yml"]["jobs"]
fail!("release.yml: its order is #{release.transform_values { |job| needs(job) }}") unless release.transform_values { |job| needs(job) } ==
  { "version" => [], "stages" => ["version"], "release" => ["stages"], "publish" => ["release"], "cases" => ["publish"] }
fail!("release.yml: it calls ci.yml and the release checks, whether it publishes or not") unless
  release["stages"].slice("uses", "if") == { "uses" => "./#{FLOWS}/ci.yml" } && release["release"].slice("uses", "if") == { "uses" => "./#{FLOWS}/release-checks.yml" }
fail!("release.yml: it publishes when it is told to, and nothing else may write") unless release["publish"]["if"] == "${{ inputs.publish }}" && release["publish"]["permissions"] == { "contents" => "write" } &&
  release.dig("version", "permissions") == READS && release.dig("stages", "permissions") == REPORTS["vuln-own"] && release["release"]["permissions"] == { "contents" => "read", "issues" => "write" }
fail!("release.yml: whoever only looks at the version calls what could not release it") unless release["version"]["uses"] == "./#{FLOWS}/reusable-version.yml" && release["publish"]["uses"] == "./#{FLOWS}/reusable-release-version.yml"
fail!("release-checks.yml: fuzzing logs issues, and nothing else there may write") unless
  own["release-checks.yml"]["jobs"].select { |_, job| job["permissions"].value?("write") }.transform_values { |job| job["permissions"] } == { "fuzz" => { "contents" => "read", "issues" => "write" } }

# The release that a repository copies has the same shape, without what only BalrogsGate needs.
copied = load("templates/release-version.yml")
fail!("templates/release-version.yml starts on #{on(copied).keys}") unless on(copied) == on(own["release.yml"])
same = ->(jobs) { jobs.transform_values { |job| job.slice("name", "if", "permissions", "with") } }
fail!("templates/release-version.yml: it reads the version, runs every stage, and then publishes") unless
  copied["jobs"].transform_values { |job| needs(job) } == { "version" => [], "stages" => ["version"], "publish" => ["stages"] } &&
  copied["jobs"].transform_values { |job| job["uses"][/reusable-[a-z-]+|ci/] } == { "version" => "reusable-version", "stages" => "ci", "publish" => "reusable-release-version" } && same.call(copied["jobs"]) == same.call(release.slice("version", "stages", "publish").merge("stages" => release["stages"].merge("permissions" => READS)))

# ---- nothing stands idle: a reusable workflow is called by one here, or a test runs it from its first step to its last
WHOLE = { "reusable-release-image.yml" => "integration/release-image-registry", "reusable-update.yml" => "integration/update-run", "reusable-release.yml" => "integration/controller-run",
          "reusable-rules.yml" => "integration/controller-run", "reusable-release-ask.yml" => "unit/release-image", "reusable-release-go.yml" => "unit/go_workflow" }.freeze
called = own.values.flat_map { |flow| flow["jobs"].values.filter_map { |job| job["uses"]&.delete_prefix("./#{FLOWS}/") } }.uniq
idle = own.keys.grep(/\Areusable-/) - called - WHOLE.keys
fail!("no workflow here calls these, and no test runs them whole: #{idle}") unless idle.empty?
WHOLE.each { |flow, test| fail!("#{test}.rb does not run #{flow}") unless File.read(File.join(ROOT, "tests/#{test}.rb")).include?(flow) }
fail!("release-checks.yml: a job that is not shown by a name") unless own["release-checks.yml"]["jobs"].values.all? { |job| job["name"] }

puts "stages: ok"
