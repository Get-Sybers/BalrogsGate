# Reads GitHub's expressions as GitHub does, as far as the workflows here use them, so that a test can ask which
# job or step would run. What it does not know it refuses.
require "json"

class Expression
  TOKEN = /\s*(?:('(?:[^']|'')*')|(\d+(?:\.\d+)?)|(&&|\|\||==|!=|[!(),<>\[\].])|([A-Za-z_][A-Za-z0-9_-]*(?:\.[A-Za-z_][A-Za-z0-9_-]*)*))/

  # `context` holds inputs, github, needs, steps, matrix; `status` is what success(), failure() and cancelled() say.
  def initialize(context, status = {})
    @context = context
    @status = { "success" => true, "failure" => false, "cancelled" => false, "always" => true }.merge(status)
  end

  def value(text)
    @tokens = []
    rest = text.strip
    until rest.empty?
      match = rest.match(/\A#{TOKEN}/) or raise "not an expression this knows: #{rest}"
      @tokens << (match[1] ? [:string, match[1][1..-2].gsub("''", "'")] : match[2] ? [:number, match[2].to_f] : match[3] ? [:sign, match[3]] : [:name, match[4]])
      rest = match.post_match.strip
    end
    result = either
    raise "left over in #{text}: #{@tokens}" unless @tokens.empty?
    result
  end

  # A value of a workflow: one expression keeps its type, and anything around it makes a text.
  def fill(text)
    return text unless text.is_a?(String) && text.include?("${{")
    whole = text.strip[/\A\$\{\{((?:(?!\}\}).)*)\}\}\z/m, 1]
    whole ? value(whole) : text.gsub(/\$\{\{(.*?)\}\}/m) { words(value(Regexp.last_match(1))) }
  end

  # Whether an `if` lets the job or step run. Without a status function it also waits for success.
  def runs?(condition)
    return @status["success"] if condition.nil?
    text = condition.to_s.strip.sub(/\A\$\{\{(.*)\}\}\z/m, '\1')
    asks = text.match?(/\b(?:success|failure|cancelled|always)\(\)/)
    (asks || @status["success"]) && truth(value(text))
  end

  def truth(value) = ![nil, false, "", 0, 0.0].include?(value)

  private

  def sign?(text) = @tokens.first == [:sign, text] && @tokens.shift
  def either = joined("||", :both) { |left| truth(left) }
  def both = joined("&&", :equal) { |left| !truth(left) }

  # Both signs give back one of their sides, as in JavaScript.
  def joined(sign, below)
    left = send(below)
    while sign?(sign)
      right = send(below)
      left = right unless yield(left)
    end
    left
  end

  def equal
    left = single
    return same(left, single) if sign?("==")
    return !same(left, single) if sign?("!=")
    return number(left) > number(single) if sign?(">")
    left
  end

  # What stands behind a value takes one thing out of it: `[key]` or `.key`.
  def single
    return !truth(single) if sign?("!")
    value = plain
    loop do
      if sign?("[")
        key = either
        sign?("]") or raise "a bracket is not closed"
      elsif sign?(".")
        key = @tokens.shift.last
      else
        return value
      end
      value = value.is_a?(Hash) ? value[key] : nil
    end
  end

  def plain
    if sign?("(")
      inside = either
      sign?(")") or raise "a bracket is not closed"
      return inside
    end
    kind, text = @tokens.shift
    return text if %i[string number].include?(kind)
    raise "unexpected #{text.inspect}" unless kind == :name
    return call(text) if sign?("(")
    { "true" => true, "false" => false, "null" => nil }.fetch(text) { text.split(".").reduce(@context) { |at, key| at.is_a?(Hash) ? at[key] : nil } }
  end

  def call(name)
    given = []
    until sign?(")")
      given << either
      sign?(",")
    end
    case name
    when *@status.keys then @status[name]
    when "contains" then given[0].is_a?(Array) ? given[0].any? { |item| same(item, given[1]) } : words(given[0]).downcase.include?(words(given[1]).downcase)
    when "startsWith" then words(given[0]).downcase.start_with?(words(given[1]).downcase)
    when "format" then words(given[0]).gsub(/\{(\d+)\}/) { words(given.fetch(Regexp.last_match(1).to_i + 1)) }
    when "toJSON" then JSON.generate(given[0])
    when "fromJSON" then JSON.parse(given[0])
    else raise "a function this does not know: #{name}"
    end
  end

  def words(value) = value.is_a?(Float) && value == value.to_i ? value.to_i.to_s : value.to_s
  def number(value) = { nil => 0.0, false => 0.0, true => 1.0, "" => 0.0 }.fetch(value) { Float(value, exception: false) || Float::NAN }

  def same(left, right)
    return left.casecmp?(right) if left.is_a?(String) && right.is_a?(String)
    left.instance_of?(right.class) ? left == right : number(left) == number(right)
  end
end
