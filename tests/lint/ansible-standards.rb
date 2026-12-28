# The Ansible standards, held as rules: every role, play and scenario of the four collections and of the stand-in. The
# numbers are the sections of the standard. ansible-lint's production profile holds what it can; this holds the rest.
# With the root of another repository as its argument it reads the collections there.
require "yaml"

ROOT = File.expand_path(ARGV[0] || "../..", ARGV[0] ? Dir.pwd : __dir__)
FOUND = []
def wrong(path, section, what) = FOUND << "#{path.delete_prefix("#{ROOT}/")}: #{section}: #{what}"
def load(path) = YAML.safe_load(File.read(path, encoding: "UTF-8"), aliases: true)

OWNED = %w[copy template file get_url unarchive].map { |name| "ansible.builtin.#{name}" }.freeze
CONDITIONS = %w[when that until failed_when changed_when].freeze
# Every task, those of a block too.
def tasks(list) = Array(list).flat_map { |task| [task, *%w[block rescue always].flat_map { |part| tasks(task[part]) }] }
# What Ansible evaluates: the inside of {{ }}, and a condition as it stands. Quoted text is no name.
def expressions(value, bare: false)
  case value
  when Hash then value.flat_map { |key, inner| expressions(inner, bare: bare || CONDITIONS.include?(key)) }
  when Array then value.flat_map { |inner| expressions(inner, bare: bare) }
  when String then (bare ? [value] : value.scan(/\{\{(.*?)\}\}/m).flatten).map { |text| text.gsub(/'(?:[^'\\]|\\.)*'|"(?:[^"\\]|\\.)*"/m, "''") }
  else []
  end
end
DOTTED = /(?<![\w.'])(?!ansible\.|get_sybers\.)[A-Za-z_]\w*(?:\[[^\]]*\])*\.(?:\d+|[A-Za-z_]\w*)\b(?!\()|[\])]\.(?:\d+|[A-Za-z_]\w*)\b(?!\()/

def judge(path, list, own)
  tasks(list).each do |task|
    name = task["name"] || "(a task without a name)"
    wrong(path, "4e", "a task has no name") unless task["name"]
    wrong(path, "5", "#{name}: inline vars") if task.key?("vars")
    # A variable stands at the end of a name, so that the rest can be searched for.
    wrong(path, "1b", "#{name}: a variable that is not at the end of the name") if name.match?(/\}\}./)
    kept = [task["register"], *task["ansible.builtin.set_fact"]&.keys].compact - ["cacheable"]
    kept.each { |key| wrong(path, "1b", "#{name}: #{key} is kept and does not begin with __#{own}_") unless key.start_with?("__#{own}_") }
    expressions(task).each do |text|
      wrong(path, "1d", "#{name}: dot notation: #{text[DOTTED]}") if text.match?(DOTTED)
      wrong(path, "5", "#{name}: default() stands in for a missing default") if text.match?(/\|\s*(?:ansible\.builtin\.)?d(?:efault)?\b/)
    end
    wrong(path, "13", "#{name}: template logic in a task") if task.to_s.include?("{%")
    task.each do |action, given|
      next unless given.is_a?(Hash)
      if OWNED.include?(action) && given["state"] != "absent"
        need = %w[owner group] + (given["state"] == "link" || given["recurse"] || action.end_with?("unarchive") ? [] : ["mode"])
        missing = need - given.keys
        wrong(path, "13", "#{name}: #{action} without #{missing.join(', ')}") unless missing.empty?
        wrong(path, "13", "#{name}: a mode that is no text") if given.key?("mode") && !given["mode"].is_a?(String)
      end
      wrong(path, "10", "#{name}: an assertion without that and fail_msg") if action == "ansible.builtin.assert" && !(given.key?("that") && given.key?("fail_msg"))
      if %w[ansible.builtin.command ansible.builtin.shell].include?(action)
        wrong(path, "3", "#{name}: a command that is not in argv form") unless given["argv"]
        wrong(path, "3", "#{name}: a command that starts a shell") if given["argv"].to_s.match?(/(?<![\w-])(?:ba|da|z|k)?sh(?![\w-])/)
        wrong(path, "9", "#{name}: a command that does not say when it changes something") unless task.key?("changed_when") || given.key?("creates")
      end
    end
    %w[shell script raw].each { |action| wrong(path, "3", "#{name}: #{action} in the place of a module") if task.key?("ansible.builtin.#{action}") || task.key?(action) }
    wrong(path, "4e", "#{name}: end_play ends the run of every host") if task["ansible.builtin.meta"] == "end_play"
    wrong(path, "2", "#{name}: a group of the inventory is named in a role") if own && task.to_s.match?(/'[a-z_]+' in group_names|groups\[\\?["']/)
  end
end

def role(dir, collection)
  own = File.basename(dir)
  wrong(dir, "1a", "its name does not begin with #{collection}_") unless own.start_with?("#{collection}_")
  %w[meta/main.yml meta/argument_specs.yml defaults/main.yml tasks/main.yml README.md].each { |file| wrong(dir, "4c", "#{file} is missing") unless File.file?("#{dir}/#{file}") }
  main = "#{dir}/tasks/main.yml"
  stages = Dir["#{dir}/tasks/*.yml"] - [main]
  wrong(dir, "4c", "its tasks are not split by stage") if stages.empty? || tasks(load(main)).none? { |task| task.key?("ansible.builtin.import_tasks") }
  wrong(dir, "10", "no stage validates its inputs") unless stages.any? { |file| File.basename(file) == "validate.yml" }
  Dir["#{dir}/tasks/*.yml"].each { |file| judge(file, load(file), own) }
  # What a task registers would take the place of a variable of the same name, unseen by whoever reads the variables.
  named = Dir["#{dir}/{defaults,vars}/*.yml"].flat_map { |file| (load(file) || {}).keys }
  Dir["#{dir}/tasks/*.yml"].flat_map { |file| tasks(load(file)).filter_map { |task| task["register"] } }.uniq.intersection(named).each { |name| wrong(dir, "1b", "a task registers #{name}, which is a variable of the role") }
  Dir["#{dir}/files/**/*"].each { |file| wrong(file, "3", "a script in a role") if File.file?(file) && (File.executable?(file) || File.extname(file).match?(/\A\.(?:sh|bash|py|rb|pl)\z/) || File.read(file, 2) == "#!") }
  Dir["#{dir}/{defaults,vars}/*.yml"].each do |file|
    wrong(file, "3", "a command that starts a shell") if File.read(file).match?(/argv:[^\n]*'(?:ba|da|z|k)?sh'/)
    wrong(file, "13", "template logic") if File.read(file).include?("{%")
    (load(file) || {}).each do |key, value|
      wrong(file, "1b", "#{key} does not begin with #{own}_") unless key.start_with?("#{own}_") || (file.include?("/vars/") && key.start_with?("__#{own}_"))
      expressions(value).each { |text| wrong(file, "1d", "#{key}: dot notation: #{text[DOTTED]}") if text.match?(DOTTED) }
      wrong(file, "7", "#{key}: a default that reads a token") if file.include?("/defaults/") && value.to_s.match?(/'env'.*TOKEN|\.env'.*TOKEN/)
    end
  end
  return unless File.file?("#{dir}/meta/argument_specs.yml") && File.file?("#{dir}/README.md") && File.file?("#{dir}/defaults/main.yml")
  options = load("#{dir}/meta/argument_specs.yml")["argument_specs"].values.map { |entry| entry["options"] || {} }.reduce({}, :merge)
  text = File.read("#{dir}/defaults/main.yml")
  # An input without a safe default is there as a comment.
  inputs = text.scan(/^(?:# )?(#{own}_\w+):/).flatten.uniq
  readme = File.read("#{dir}/README.md")
  (inputs - options.keys).each { |key| wrong(dir, "4c", "#{key} is not in argument_specs.yml") }
  (options.keys - inputs).each { |key| wrong(dir, "5", "#{key} is not in defaults/main.yml") }
  options.each { |key, option| wrong(dir, "4c", "#{key} has no type or no description") unless option["type"] && option["description"] }
  inputs.each { |key| wrong(dir, "11", "README.md does not name #{key}") unless readme.include?("`#{key}`") }
  %w[Outcome Fails Idempotent Rollback Privileges].each { |word| wrong(dir, "11", "README.md does not say: #{word}") unless readme.match?(/^\| #{word}/) }
end

collections = Dir["#{ROOT}/{,tests/collections/}ansible_collections/get_sybers/*/galaxy.yml"].map { |file| File.dirname(file) }.sort
wrong(ROOT, "1a", "there is no collection") if collections.empty?
collections.each do |dir|
  collection = File.basename(dir)
  galaxy = load("#{dir}/galaxy.yml")
  wrong(dir, "1a", "its folder and its name differ") unless galaxy.values_at("namespace", "name") == ["get_sybers", collection]
  %w[meta/runtime.yml requirements.yml README.md CHANGELOG.md .ansible-lint].each { |file| wrong(dir, "4d", "#{file} is missing") unless File.file?("#{dir}/#{file}") }
  wrong(dir, "1c", "molecule goes into the artifact") unless Array(galaxy["build_ignore"]).include?("extensions/molecule")
  galaxy["dependencies"].to_h.each { |name, bound| wrong(dir, "4a", "#{name} is not bounded on both sides") unless bound.match?(/\A>=[\d.]+,<[\d.]+\z/) }
  floor = File.file?("#{dir}/meta/runtime.yml") && load("#{dir}/meta/runtime.yml")["requires_ansible"].delete(">=")
  roles = Dir["#{dir}/roles/*"].select { |path| File.directory?(path) }.sort
  roles.each do |path|
    role(path, collection)
    own = File.basename(path)
    info = load("#{path}/meta/main.yml")
    wrong(path, "4a", "min_ansible_version is not #{floor}") unless info.dig("galaxy_info", "min_ansible_version") == floor
    wrong(path, "4c", "dependencies are not declared") unless info.key?("dependencies")
    # Document 05 puts the scenarios of a collection into extensions/molecule/.
    %w[default negative].each do |kind|
      scenario = "#{dir}/extensions/molecule/#{own}_#{kind}"
      # A playbook that scenarios share is named in their settings.
      settings = File.file?("#{scenario}/molecule.yml") ? load("#{scenario}/molecule.yml") : {}
      named = settings.dig("provisioner", "playbooks") || {}
      # With this step Molecule also forgets the last run. Without it a second one on the same machine skips its preparation.
      steps = settings.dig("scenario", "test_sequence") || []
      wrong(path, "10", "#{own}_#{kind} does not begin and end with destroy") unless steps.first == "destroy" && steps.last == "destroy"
      %w[molecule prepare converge verify destroy].each { |step| wrong(path, "10", "no #{own}_#{kind}/#{step}.yml") unless File.file?("#{scenario}/#{named.fetch(step, "#{step}.yml")}") }
      wrong(path, "10", "#{own}_#{kind} has no fixture") if File.directory?(scenario) && Dir["#{scenario}/testdata/**/*"].empty?
      Dir["#{scenario}/*.yml"].each do |file|
        next if File.basename(file) == "molecule.yml"
        Array(load(file)).each { |play| judge(file, play["tasks"], own) unless play.key?("ansible.builtin.import_playbook") }
      end
    end
  end
  Dir["#{dir}/extensions/molecule/shared/*.yml"].each { |file| load(file).each { |play| judge(file, play["tasks"], collection) } }
  Dir["#{dir}/extensions/molecule/*/tasks/*.yml"].each { |file| judge(file, load(file), collection) }
  Dir["#{dir}/playbooks/*.yml"].each do |file|
    wrong(file, "1b", "a playbook is named verb_noun") unless File.basename(file, ".yml").match?(/\A(?:check|compare|deploy|find|install|lint|plan|raise)_[a-z_]+\z/)
    load(file).each do |play|
      next if play.key?("ansible.builtin.import_playbook")
      wrong(file, "4b", "#{play['name']}: roles and tasks in one play") if play.key?("roles") && play.key?("tasks")
      wrong(file, "8", "#{play['name']}: become on a whole play") if play["become"]
      wrong(file, "5", "#{play['name']}: vars on a play") if play.key?("vars")
      judge(file, play["tasks"], nil) if play["tasks"]
    end
  end
end

# A script that every collection has is the same one.
Dir[*collections.map { |dir| "#{dir}/scripts/*.py" }].group_by { |file| File.basename(file) }.each do |name, copies|
  wrong(copies.first, "2", "#{name} is another one than in #{copies.last}") unless copies.map { |file| File.read(file) }.uniq.size == 1
end

if FOUND.empty?
  puts "ansible standards: ok (#{collections.size} collections)"
else
  puts FOUND.uniq
  raise "#{FOUND.uniq.size} places do not follow the Ansible standards"
end
