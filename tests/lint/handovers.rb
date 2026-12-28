# What one job hands to another is a single file, as it is. A zip would be unpacked by code of the action that Node.js has
# deprecated, and it says so in the log of every job. GitHub calls such a file by its own name, so the artifact has that name too.
require "yaml"

ROOT = File.expand_path("../..", __dir__)
# These are for people, who take them from the page of the run: no job does.
FOR_PEOPLE = { "reusable-fuzz.yml" => ["fuzz-${{ strategy.job-index }}"], "scorecard.yml" => ["SARIF file"] }.freeze

def steps(flow, action) = flow.fetch("jobs").values.flat_map { |job| job["steps"] || [] }.select { |step| step["uses"].to_s.start_with?("actions/#{action}@") }.map { |step| step["with"] || {} }

def problems(file, flow)
  steps(flow, "upload-artifact").reject { |with| FOR_PEOPLE.fetch(file, []).include?(with["name"]) }.filter_map do |with|
    next "#{with['name']} is zipped" unless with["archive"] == false
    next "#{with['name']} is more than one file" if with["path"].to_s.match?(/[*?\n]/) || with["path"].to_s.end_with?("/")
    # The last part of the path, whose expressions may hold a slash of their own.
    next if with["path"].to_s == with["name"] || with["path"].to_s.end_with?("/#{with['name']}")
    "#{with['name']} is a file of another name: #{with['path']}"
  end
end

flows = Dir[File.join(ROOT, ".github/workflows/*.yml"), File.join(ROOT, "templates/*.yml")].map { |file| [File.basename(file), YAML.safe_load_file(file)] }.select { |_, flow| flow.is_a?(Hash) && flow.key?("jobs") }
bad = flows.flat_map { |file, flow| problems(file, flow).map { |problem| "#{file}: #{problem}" } }
raise bad.join("\n") unless bad.empty?
taken = flows.flat_map { |file, flow| steps(flow, "download-artifact").map { |with| [file, with["name"] || with["pattern"]] } }
raise "the list knows a name that a job takes: #{taken}" if taken.any? { |file, name| FOR_PEOPLE.fetch(file, []).include?(name) }
raise "a job takes what it does not name: #{taken}" if taken.empty? || taken.any? { |_, name| name.to_s.empty? }

flow = ->(with) { { "jobs" => { "a" => { "steps" => [{ "uses" => "actions/upload-artifact@abc", "with" => with }] } } } }
raise "one file is refused" unless problems("x.yml", flow.call({ "name" => "a.tar", "path" => "${{ runner.temp }}/a.tar", "archive" => false })).empty?
{ "a zip" => { "name" => "a.tar", "path" => "x/a.tar" }, "another name" => { "name" => "a", "path" => "x/a.tar", "archive" => false }, "many files" => { "name" => "*.json", "path" => "x/*.json", "archive" => false } }.each do |what, with|
  raise "#{what} passed" unless problems("x.yml", flow.call(with)).size == 1
end
puts "handovers: ok"
