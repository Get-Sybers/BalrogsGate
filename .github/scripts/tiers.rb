# Reads the steps of a reusable workflow as they are written, for the scripts here that put them together in one job.
module Tiers
  ROOT = File.expand_path("../..", __dir__)

  module_function

  def path(name) = File.join(ROOT, ".github/workflows/reusable-#{name}.yml")
  def source(name) = File.read(path(name), encoding: "UTF-8")

  # The steps of one job as they are written, each from its `- name` to the next.
  def steps(name, job)
    body = source(name)[/^  #{job}:\n(.*?)(?=^  [a-z][a-z-]*:\n|\z)/m, 1] or raise "reusable-#{name}.yml has no job #{job}"
    body[/^    steps:\n(.*)\z/m, 1].split(/^(?=      - name: )/).reject(&:empty?).map { |step| "#{step.rstrip}\n" }
  end

  def title(step) = step[/\A      - name: (.*)$/, 1]

  # The text under `inputs:` of what may call the workflow.
  def inputs(name) = source(name)[/^    inputs:\n(.*?)(?=^\S|^    [a-z])/m, 1].rstrip

  # Every pin of these workflows. Two that pin a tool differently are a mistake.
  def pins(names)
    pins = names.flat_map { |name| source(name)[/^env:\n(.*?)(?=^\S)/m, 1].to_s.lines.grep(/^  [A-Z]/).map(&:rstrip) }.uniq
    raise "the tiers pin a tool differently" if pins.map { |pin| pin[/\w+/] }.uniq.size != pins.size
    pins
  end

  # `--print` shows the file, and without it the file is written.
  def write(name, text)
    if ARGV == ["--print"] then print text else File.write(path(name), text) end
  end
end
