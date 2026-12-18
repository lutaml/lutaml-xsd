# frozen_string_literal: true

require "date"

module Lutaml
  module Xsd
    module Validation
      # Evaluates XSD 1.1 assertion tests (xs:assert and xs:assertion
      # facets) without a native engine. Supports the common XPath 1.0
      # forms plus the XPath 2.0 conveniences used by assertions
      # (word operators, current-date comparisons, castable-as, simple
      # instance-of, tuple/range equality). Unsupported expressions
      # raise UnsupportedAssertion so the caller can fail closed.
      class AssertionEvaluator
        class UnsupportedAssertion < StandardError; end

        XSD_NAMESPACE = EngineContext::XSD_NAMESPACE
        WORD_OPERATORS = {
          "eq" => "=", "ne" => "!=", "lt" => "<", "le" => "<=",
          "gt" => ">", "ge" => ">="
        }.freeze
        NUMERIC_BUILTINS = %w[
          integer int long short byte decimal
        ].freeze
        FLOAT_BUILTINS = %w[float double].freeze

        attr_reader :assertion, :test

        def initialize(xml_element, assertion, schema_def, repository,
                       simple_facet: false)
          @xml_element = xml_element
          @assertion = assertion
          @schema_def = schema_def
          @repository = repository
          @simple_facet = simple_facet
          @node = xml_element.moxml_element
          @value = xml_element.text_content.to_s
          @test = strip_comments(assertion.test.to_s).strip
          @namespaces = static_namespaces
        end

        # @return [Boolean]
        def evaluate
          return true if @test.empty?

          if @simple_facet && @test.match?(/\b(?:position|last)\s*\(/)
            return false
          end

          verdict = evaluate_direct(@test)
          return verdict unless verdict.nil?

          evaluate_xpath(@test)
        end

        private

        def static_namespaces
          merged = {}
          [@repository.owner_schema_for(@schema_def), @schema_def, @assertion]
            .each do |model|
              next unless model

              declarations = model.xmlns_declarations
              next unless declarations.is_a?(Hash)

              declarations.each { |prefix, uri| merged[prefix.to_s] = uri.to_s }
            end
          merged["xs"] ||= XSD_NAMESPACE
          merged["xsd"] ||= XSD_NAMESPACE
          merged
        rescue StandardError
          { "xs" => XSD_NAMESPACE }
        end

        def evaluate_direct(expr)
          verdict = castable_check(expr)
          return verdict unless verdict.nil?

          verdict = current_date_check(expr)
          return verdict unless verdict.nil?

          verdict = tuple_equality_check(expr)
          return verdict unless verdict.nil?

          instance_check(expr)
        end

        def castable_check(expr)
          match = expr.match(
            /\A(.+?)\s+castable\s+as\s+(?:(?:xs|xsd):)?([A-Za-z]+)\s*\z/,
          )
          return nil unless match

          operand = match[1].strip
          type = match[2]
          return false if @simple_facet && operand_missing_context?(operand)

          value = operand_value(operand)
          lexical_valid?(type, value)
        end

        def current_date_check(expr)
          match = expr.match(
            /\A(.+?)\s+(lt|le|gt|ge|eq|ne)\s+current-date\(\s*\)\s*\z/,
          )
          return nil unless match

          operand = match[1].strip
          return false if @simple_facet && operand_missing_context?(operand)

          raw = operand_value(operand)
          target = parse_date(raw)
          return false if target.nil?

          today = Date.today
          compare_matches?(target <=> today, match[2])
        end

        def tuple_equality_check(expr)
          match = expr.match(/\A(.+?)\s*(?:=|eq)\s*\((.*)\)\s*\z/m)
          return nil unless match

          inner = match[2]
          return nil unless inner.match?(/\bto\b/) || inner.include?(",")

          left = operand_value(match[1].strip)
          items = split_top_level(inner, ",")
          members = items.flat_map { |item| range_items(item) }
          return false if members.empty?

          members.any? { |member| values_equal?(left, member) }
        end

        def instance_check(expr)
          match = expr.match(
            /\A(.+?)\s+instance\s+of\s+attribute\s*\(\s*[^,]+,\s*([^)]+)\)\z/,
          )
          if match
            lhs = match[1].strip
            type = match[2].strip.split(":").last
            name = attribute_name_from_path(lhs)
            return nil unless name

            attr = xml_attribute(name)
            return false unless attr

            return lexical_valid?(type, attr.value.to_s)
          end

          match = expr.match(
            /\A\$value\s+instance\s+of\s+(?:xs|xsd):([A-Za-z]+)\*?\z/,
          )
          if match
            return lexical_valid?(match[1], @value)
          end

          nil
        end

        def attribute_name_from_path(path)
          match = path.match(/@([A-Za-z_][\w.:-]*)\z/)
          return nil unless match

          match[1].split(":").last
        end

        def xml_attribute(name)
          @xml_element.attributes.find { |attr| attr.name.to_s == name }
        end

        def range_items(item)
          text = item.strip
          range = text.match(/\A(-?\d+)\s+to\s+(-?\d+)\z/)
          if range
            from = range[1].to_i
            to = range[2].to_i
            return [] if to < from

            return (from..to).to_a.map(&:to_s)
          end

          unquoted = text.match(/\A(['"])(.*)\1\z/m)
          [unquoted ? unquoted[2] : text]
        end

        def split_top_level(text, separator)
          parts = []
          start = 0
          depth = 0
          quote = nil
          text.each_char.with_index do |char, index|
            if quote
              quote = nil if char == quote
            elsif ["'", '"'].include?(char)
              quote = char
            elsif ["(", "["].include?(char)
              depth += 1
            elsif [")", "]"].include?(char)
              depth -= 1
            elsif depth.zero? && char == separator
              parts << text[start...index]
              start = index + 1
            end
          end
          parts << text[start..].to_s
          parts
        end

        def values_equal?(left, right)
          return true if left.to_s == right.to_s

          left_f = numeric_value(left)
          right_f = numeric_value(right)
          !left_f.nil? && !right_f.nil? && left_f == right_f
        end

        def numeric_value(value)
          text = value.to_s.strip
          return nil unless text.match?(/\A[+-]?\d+(?:\.\d+)?\z/)

          text.include?(".") ? text.to_f : text.to_i
        end

        def compare_matches?(comparison, operator)
          return false if comparison.nil?

          case operator
          when "lt" then comparison.negative?
          when "le" then comparison <= 0
          when "gt" then comparison.positive?
          when "ge" then comparison >= 0
          when "eq" then comparison.zero?
          when "ne" then !comparison.zero?
          else false
          end
        end

        def parse_date(value)
          text = value.to_s.strip
          match = text.match(/\A(-?\d{4,})-(\d{2})-(\d{2})/)
          return nil unless match

          Date.new(match[1].to_i, match[2].to_i, match[3].to_i)
        rescue ArgumentError
          nil
        end

        def lexical_valid?(type, value)
          text = value.to_s.strip
          case type
          when *NUMERIC_BUILTINS
            answer = ValueSpace.lexical_answer("xs:#{type}", text)
            !answer.nil? && answer

          when *FLOAT_BUILTINS
            text.match?(/\A[+-]?(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d+)?\z/) ||
              %w[INF -INF NaN].include?(text)
          else
            answer = ValueSpace.lexical_answer("xs:#{type}", text)
            return answer unless answer.nil?

            raise UnsupportedAssertion, "Unsupported type in assertion: #{type}"
          end
        end

        def operand_missing_context?(operand)
          text = operand.strip
          text == "." || text == "data(.)" || text.start_with?("string(.)")
        end

        def operand_value(operand)
          text = operand.strip
          return @value if ["$value", "string($value)"].include?(text)

          if [".", "data(.)", "string(.)"].include?(text)
            if @xml_element.children.any?
              raise UnsupportedAssertion,
                    "Context item is element content, not an atomic value"
            end

            return @value
          end

          literal = text.match(/\A(['"])(.*)\1\z/m)
          return literal[2] if literal

          evaluate_xpath_string(text)
        end

        def evaluate_xpath_string(expr)
          lowered = lower(expr)
          result = @node.xpath(lowered, filtered_namespaces(lowered))
          if result.is_a?(Moxml::NodeSet)
            first = result.first
            return "" unless first
            return first.value.to_s if first.is_a?(Moxml::Attribute)
            return first.text.to_s if first.is_a?(Moxml::Element)

            return first.to_s
          end

          result.to_s
        rescue StandardError => e
          raise UnsupportedAssertion, e.message
        end

        def evaluate_xpath(expr)
          lowered = lower(expr)
          result = @node.xpath(lowered, filtered_namespaces(lowered))
          boolean_result(result)
        rescue UnsupportedAssertion
          raise
        rescue StandardError => e
          raise UnsupportedAssertion, "#{e.class}: #{e.message}"
        end

        def lower(expr)
          text = transform_outside_strings(expr) do |segment|
            segment
              .gsub(/\$value\b/, "string(.)")
              .gsub(/\bexists\s*\(/, "boolean(")
              .gsub(/\b(?:xs|xsd):(?:#{NUMERIC_BUILTINS.join('|')})\s*\(/,
                    "number(")
              .gsub(/\bdata\s*\(/, "string(")
              .gsub(/\bnormalize-space\s*\(\s*\)/, "normalize-space(.)")
              .gsub(/\b(#{WORD_OPERATORS.keys.join('|')})\b/) do
                WORD_OPERATORS[Regexp.last_match(1)]
              end
          end
          text = rewrite_empty_calls(text)
          validate_supported_expression(text)
          text
        end

        def rewrite_empty_calls(text)
          out = text
          pattern = /\bempty\s*\(([^()]*(?:\([^()]*\)[^()]*)*)\)/
          loop do
            replaced = out.gsub(pattern) { "not(boolean(#{Regexp.last_match(1)}))" }
            break if replaced == out

            out = replaced
          end
          out
        end

        def validate_supported_expression(text)
          if text.match?(/\b(?:xs|xsd):(?:date|dateTime|time|duration|QName)\s*\(/)
            raise UnsupportedAssertion, "Unsupported XPath constructor"
          end
          if text.match?(/\b(?:matches|if|every|some|current-date|current-dateTime)\b/)
            raise UnsupportedAssertion, "Unsupported XPath 2.0 expression"
          end
          if text.match?(/\b(?:castable\s+as|instance\s+of)\b/)
            raise UnsupportedAssertion, "Unsupported XPath 2.0 expression"
          end
          if text.match?(/\bto\b/)
            raise UnsupportedAssertion, "Unsupported range expression"
          end
        end

        def transform_outside_strings(text)
          result = +""
          segment = +""
          quote = nil
          text.each_char do |char|
            if quote
              result << char
              quote = nil if char == quote
            elsif ["'", '"'].include?(char)
              result << yield(segment)
              segment = +""
              quote = char
              result << char
            else
              segment << char
            end
          end
          result << yield(segment)
          result
        end

        def filtered_namespaces(expr)
          unquoted = expr.gsub(/'[^']*'|"[^"]*"/, " ")
          prefixes = unquoted.scan(/(?<![\w:-])([A-Za-z_][\w.-]*):(?!:)/)
            .flatten.uniq
          return {} if prefixes.empty?

          selected = {}
          prefixes.each do |prefix|
            uri = @namespaces[prefix.to_s]
            raise UnsupportedAssertion, "Unbound prefix #{prefix}" if uri.nil? || uri.empty?

            selected[prefix.to_s] = uri
          end
          selected
        end

        def boolean_result(result)
          return result if [true, false].include?(result)
          return !result.empty? if result.is_a?(Moxml::NodeSet)
          return !result.empty? if result.is_a?(Array)
          return !result.zero? if result.is_a?(Numeric)
          return !result.empty? if result.is_a?(String)

          !result.nil?
        end

        def strip_comments(text)
          text.gsub(/\(:.*?:\)/m, " ")
        end
      end
    end
  end
end
