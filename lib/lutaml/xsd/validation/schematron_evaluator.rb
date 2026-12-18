# frozen_string_literal: true

module Lutaml
  module Xsd
    module Validation
      # Evaluates parsed ISO Schematron rulesets against an instance
      # document, publishing assert failures as errors and report
      # firings as warnings through the ResultCollector.
      #
      # The expression adapter lowers the XPath 2.0 forms common in
      # standards-document Schematron rulesets onto the XPath 1.0
      # engine (matches, if/then/else, every/some satisfiers,
      # current(), exists/empty, || concatenation, word operators and
      # tuple sequences). Unsupported expressions are recorded as an
      # informative schematron_unsupported finding rather than a false
      # validation verdict.
      class SchematronEvaluator
        class UnsupportedExpression < StandardError; end

        XSD_NAMESPACE = "http://www.w3.org/2001/XMLSchema"
        XML_NAMESPACE = "http://www.w3.org/XML/1998/namespace"
        QUOTES = ["'", '"'].freeze
        OPEN_BRACKETS = ["(", "["].freeze
        CLOSE_BRACKETS = [")", "]"].freeze

        def initialize(rulesets, repository: nil, phase: nil)
          @rulesets = Array(rulesets)
          @repository = repository
          @phase = phase
          @unsupported = Set.new
        end

        def evaluate(document, collector)
          moxml_document = document.is_a?(XmlDocument) ? document.moxml_document : document
          return unless moxml_document

          @rulesets.each do |ruleset|
            evaluate_ruleset(ruleset, moxml_document, collector)
          end
        end

        private

        def evaluate_ruleset(ruleset, document, collector)
          ruleset.patterns_for_phase(@phase).each do |pattern|
            next unless pattern

            claimed = Set.new
            pattern.rules.each do |rule|
              nodes = match_rule_context(document, rule.context,
                                         ruleset.namespaces)
              nodes.each do |node|
                path = absolute_path(node)
                next if claimed.include?(path)

                claimed << path
                bindings = build_bindings(node, ruleset, pattern, rule,
                                          ruleset.namespaces)
                evaluate_assertions(node, ruleset, pattern, rule, bindings,
                                    collector, path)
              end
            end
          end
        end

        def match_rule_context(document, context, namespaces)
          selection = context_selection(context)
          return [] if selection.empty?

          result = document.xpath(selection,
                                  namespaces_for(selection, namespaces))
          result.is_a?(Moxml::NodeSet) ? result.to_a : Array(result)
        rescue StandardError
          []
        end

        def context_selection(context)
          branches = split_top_level_operator(context.to_s.strip, "|")
          branches.filter_map do |branch|
            text = branch.strip
            next if text.empty?

            if text.start_with?("/", "(", ".", "self::")
              text
            else
              "//#{text}"
            end
          end.join(" | ")
        end

        def build_bindings(node, ruleset, pattern, rule, namespaces)
          bindings = {}
          [ruleset.lets, ruleset.phase_lets(@phase), pattern.lets,
           rule.lets].each do |lets|
            Array(lets).each do |let|
              next if let.name.to_s.empty?

              value = evaluate_let(node, let.value, namespaces, bindings)
              bindings[let.name] = xpath_string_literal(value)
            end
          end
          bindings
        end

        def evaluate_let(node, expression, namespaces, bindings)
          text = normalize_expression(expression, node, bindings)
          lowered = lower_leaf_expression(text)
          result = xpath_eval(node, "string(#{lowered})", namespaces)
          result.to_s
        rescue UnsupportedExpression
          ""
        end

        def evaluate_assertions(node, ruleset, pattern, rule, bindings,
                                collector, path)
          rule.assertions.each do |assertion|
            holds = truth(node, assertion.test, ruleset.namespaces, bindings)
            fire = assertion.kind == :report ? holds : !holds
            next unless fire

            emit_finding(collector, ruleset, pattern, rule, assertion, path,
                         node, bindings)
          rescue UnsupportedExpression => e
            record_unsupported(collector, ruleset, assertion, path, e)
          end
        end

        def emit_finding(collector, ruleset, pattern, _rule, assertion, path,
                         node = nil, bindings = {})
          id = assertion.id.to_s
          kind = assertion.kind == :report ? "report" : "assert"
          message = render_assertion_message(
            assertion, ruleset, node, bindings
          )
          if message.empty?
            message = "Schematron #{kind} failed: #{assertion.test}"
          end
          severity = if assertion.kind == :report
                       report_severity(assertion.role)
                     else
                       assert_severity(assertion.role)
                     end
          collector.add_issue(
            ValidationError.new(
              code: "schematron_#{kind}",
              message: message,
              severity: severity,
              location: path,
              context: {
                schematron_id: id.empty? ? nil : id,
                pattern: pattern&.id,
                ruleset: ruleset.title,
                test: assertion.test,
              },
            ),
          )
        end

        def render_assertion_message(assertion, ruleset, node, bindings)
          message = render_template(
            assertion.message_parts, assertion.message,
            node, ruleset.namespaces, bindings
          )
          diagnostics = Array(assertion.diagnostics).filter_map do |diag_id|
            diagnostic = ruleset.diagnostics[diag_id.to_s]
            next unless diagnostic

            text = render_template(
              diagnostic.message_parts, diagnostic.message,
              node, ruleset.namespaces, bindings
            )
            text unless text.empty?
          end
          return message if diagnostics.empty?

          if message.empty?
            diagnostics.join("; ")
          else
            "#{message} (#{diagnostics.join('; ')})"
          end
        end

        def render_template(parts, plain_message, node, namespaces, bindings)
          has_parts = parts&.any? do |kind, value|
            kind != :text || value.to_s.match?(/\S/)
          end
          return plain_message.to_s.strip unless has_parts

          rendered = parts.map do |kind, value|
            case kind
            when :text
              value.to_s
            when :name
              node_name(node)
            when :value_of
              evaluate_value_of(node, value.to_s, namespaces, bindings)
            else
              ""
            end
          end.join
          rendered.gsub(/\s+/, " ").strip
        end

        def node_name(node)
          return "" unless node

          node.name.to_s
        rescue StandardError
          ""
        end

        def evaluate_value_of(node, expression, namespaces, bindings)
          return "" unless node && !expression.strip.empty?

          text = normalize_expression(expression, node, bindings)
          lowered = lower_leaf_expression(text)
          xpath_string(xpath_eval(node, "string(#{lowered})", namespaces))
        rescue UnsupportedExpression
          ""
        end

        def assert_severity(role)
          case role.to_s.downcase
          when "warning", "warn" then :warning
          when "information", "info" then :info
          else :error
          end
        end

        def report_severity(role)
          case role.to_s.downcase
          when "error", "fatal" then :error
          when "information", "info" then :info
          else :warning
          end
        end

        def record_unsupported(collector, ruleset, assertion, path, error)
          key = [ruleset.source_path || ruleset.title, assertion.id,
                 assertion.test]
          return if @unsupported.include?(key)

          @unsupported << key
          collector.add_issue(
            ValidationError.new(
              code: "schematron_unsupported",
              message: "Schematron expression could not be evaluated: " \
                       "#{error.message}",
              severity: :info,
              location: path,
              context: {
                schematron_id: assertion.id,
                ruleset: ruleset.title,
                test: assertion.test,
              },
            ),
          )
        end

        # ---- expression adapter ----

        def truth(node, expression, namespaces, bindings)
          text = strip_comments(expression.to_s)
          text = normalize_expression(text, node, bindings)
          text = strip_outer_parens(text.strip)
          return false if text.empty?

          branch = parse_if(text)
          if branch
            condition, then_part, else_part = branch
            chosen = if truth(node, condition, namespaces, bindings)
                       then_part
                     else
                       else_part
                     end
            return truth(node, chosen, namespaces, bindings)
          end

          quantifier = parse_quantifier(text)
          if quantifier
            return quantifier_holds?(node, quantifier, namespaces,
                                     bindings)
          end

          parts = split_top_level_keyword(text, "or")
          if parts.size > 1
            return parts.any? do |part|
              truth(node, part, namespaces, bindings)
            end
          end

          parts = split_top_level_keyword(text, "and")
          if parts.size > 1
            return parts.all? do |part|
              truth(node, part, namespaces, bindings)
            end
          end

          inner = strip_call(text, "not")
          unless inner.nil?
            return !truth(node, inner, namespaces, bindings)
          end

          matches_args = parse_call_arguments(text, "matches")
          if matches_args
            return evaluate_matches(node, matches_args, namespaces, bindings)
          end

          lowered = lower_leaf_expression(text)
          result = xpath_eval(node, lowered, namespaces)
          xpath_boolean(result)
        end

        def normalize_expression(expression, node, bindings)
          text = strip_comments(expression.to_s)
          text = substitute_current(text, node)
          substitute_variables(text, bindings)
        end

        def parse_if(text)
          match = text.match(/\Aif\b\s*/)
          return nil unless match

          cursor = match.end(0)
          return nil unless text[cursor] == "("

          close = matching_close_index(text, cursor)
          return nil unless close

          condition = text[(cursor + 1)...close]
          rest = text[(close + 1)..].to_s.strip
          then_match = rest.match(/\Athen\b\s*/)
          return nil unless then_match

          remainder = rest[then_match.end(0)..].to_s
          else_at = find_top_level_keyword(remainder, "else", 0)
          return nil unless else_at

          [condition, remainder[0...else_at[0]].strip,
           remainder[else_at[1]..].to_s.strip]
        end

        def parse_quantifier(text)
          match = text.match(/\A(every|some)\s+\$([A-Za-z_][\w.-]*)\s+in\s+/)
          return nil unless match

          cursor = match.end(0)
          satisfies = find_top_level_keyword(text, "satisfies", cursor)
          return nil unless satisfies

          sequence = text[cursor...satisfies[0]]
          condition = text[satisfies[1]..].to_s
          {
            kind: match[1],
            variable: match[2],
            sequence: sequence,
            condition: condition,
          }
        end

        def quantifier_holds?(node, quantifier, namespaces, bindings)
          items = evaluate_sequence(node, quantifier[:sequence], namespaces,
                                    bindings)
          results = items.map do |item|
            binding = binding_expression(item, node)
            scoped = bindings.merge(quantifier[:variable] => binding)
            truth(node, quantifier[:condition], namespaces, scoped)
          end
          quantifier[:kind] == "every" ? results.all? : results.any?
        end

        def evaluate_sequence(node, expression, namespaces, bindings)
          text = normalize_expression(expression, node, bindings)
          text = strip_outer_parens(text.strip)
          parts = split_top_level_operator(text, ",")
          parts.flat_map do |part|
            lowered = lower_leaf_expression(part.strip)
            next [] if lowered.empty?

            result = xpath_eval(node, lowered, namespaces)
            if result.is_a?(Moxml::NodeSet)
              result.to_a
            elsif result.is_a?(Array)
              result
            else
              [result]
            end
          end
        end

        def binding_expression(item, _context_node)
          case item
          when Moxml::Node
            absolute_path(item)
          when true
            "true()"
          when false
            "false()"
          when Numeric
            item.to_s
          else
            xpath_string_literal(item.to_s)
          end
        end

        def parse_call_arguments(text, function_name)
          stem = text.strip
          match = stem.match(/\A#{Regexp.escape(function_name)}\s*/)
          return nil unless match

          cursor = match.end(0)
          return nil unless stem[cursor] == "("

          close = matching_close_index(stem, cursor)
          return nil unless close == stem.length - 1

          arguments = split_top_level_operator(stem[(cursor + 1)...close], ",")
          arguments.map(&:strip)
        end

        def strip_call(text, function_name)
          arguments = parse_call_arguments(text, function_name)
          return nil unless arguments && arguments.size == 1

          arguments.first
        end

        def evaluate_matches(node, arguments, namespaces, bindings)
          return false if arguments.size < 2

          subject = evaluate_string_argument(node, arguments[0], namespaces,
                                             bindings)
          pattern = evaluate_string_argument(node, arguments[1], namespaces,
                                             bindings)
          flags_text = if arguments.size >= 3
                         evaluate_string_argument(node, arguments[2],
                                                  namespaces, bindings)
                       else
                         ""
                       end
          flags = 0
          flags |= Regexp::IGNORECASE if flags_text.include?("i")
          flags |= Regexp::MULTILINE if flags_text.include?("m") ||
            flags_text.include?("s")
          flags |= Regexp::EXTENDED if flags_text.include?("x")
          Regexp.new(pattern, flags).match?(subject)
        rescue RegexpError => e
          raise UnsupportedExpression, "matches regex: #{e.message}"
        end

        def evaluate_string_argument(node, argument, namespaces, bindings)
          text = normalize_expression(argument, node, bindings).strip
          unquoted = unquote_literal(text)
          return unquoted unless unquoted.nil?

          lowered = lower_leaf_expression(text)
          result = xpath_eval(node, "string(#{lowered})", namespaces)
          xpath_string(result)
        end

        def unquote_literal(text)
          return nil unless text.length >= 2

          quote = text[0]
          return nil unless ["'", '"'].include?(quote) && text.end_with?(quote)

          text[1..-2]
        end

        def lower_leaf_expression(text)
          result = rewrite_tuple_commas(text)
          result = rewrite_concat(result)
          transform_outside_strings(result) do |segment|
            segment
              .gsub(/(?<![\w-])exists\s*\(/, "boolean(")
              .gsub(/\bnormalize-space\s*\(\s*\)/, "normalize-space(.)")
              .gsub(/\beq\b/, "=")
              .gsub(/\bne\b/, "!=")
              .gsub(/\ble\b/, "<=")
              .gsub(/\bge\b/, ">=")
              .gsub(/\blt\b/, "<")
              .gsub(/\bgt\b/, ">")
          end
        end

        def rewrite_concat(text)
          rebuilt = +""
          quote = nil
          index = 0
          while index < text.length
            char = text[index]
            if quote
              rebuilt << char
              quote = nil if char == quote
              index += 1
            elsif QUOTES.include?(char)
              quote = char
              rebuilt << char
              index += 1
            elsif char == "("
              close = matching_close_index(text, index)
              if close
                previous = previous_nonspace_char(text, index)
                inner = text[(index + 1)...close]
                inside = rewrite_paren_inner(inner, previous)
                rebuilt << "(" << inside << ")"
                index = close + 1
              else
                rebuilt << char
                index += 1
              end
            else
              rebuilt << char
              index += 1
            end
          end
          parts = split_top_level_operator(rebuilt, "||")
          return rebuilt if parts.size == 1

          "concat(#{parts.map(&:strip).join(', ')})"
        end

        def rewrite_paren_inner(inner, previous_char)
          if previous_char&.match?(/[A-Za-z0-9_:-]/)
            arguments = split_top_level_operator(inner, ",")
            arguments.map do |argument|
              rewrite_concat(argument.strip)
            end.join(", ")
          else
            rewrite_concat(inner)
          end
        end

        def rewrite_tuple_commas(text)
          stack = []
          output = +""
          quote = nil
          index = 0
          while index < text.length
            char = text[index]
            if quote
              output << char
              quote = nil if char == quote
            elsif QUOTES.include?(char)
              quote = char
              output << char
            elsif char == "("
              previous = previous_nonspace_char(text, index)
              function_paren = previous&.match?(/[A-Za-z0-9_:\-)\]*]/)
              stack << (function_paren ? "fn" : "tuple")
              output << char
            elsif char == "["
              stack << "index"
              output << char
            elsif CLOSE_BRACKETS.include?(char)
              stack.pop
              output << char
            elsif char == "," && stack.last == "tuple"
              output << " | "
            else
              output << char
            end
            index += 1
          end
          output
        end

        def previous_nonspace_char(text, index)
          cursor = index - 1
          while cursor >= 0
            char = text[cursor]
            return char unless char.match?(/\s/)

            cursor -= 1
          end
          nil
        end

        def transform_outside_strings(text)
          result = +""
          segment = +""
          quote = nil
          text.each_char do |char|
            if quote
              result << char
              if char == quote
                quote = nil
              end
            elsif QUOTES.include?(char)
              result << yield(segment) if block_given?
              segment = +""
              quote = char
              result << char
            else
              segment << char
            end
          end
          result << (block_given? ? yield(segment) : segment)
          result
        end

        def substitute_current(text, node)
          path = absolute_path(node)
          transform_outside_strings(text) do |segment|
            segment.gsub(/\bcurrent\s*\(\s*\)/, path)
          end
        end

        def substitute_variables(text, bindings)
          return text if bindings.empty?

          result = +""
          quote = nil
          index = 0
          while index < text.length
            char = text[index]
            if quote
              result << char
              quote = nil if char == quote
              index += 1
            elsif QUOTES.include?(char)
              quote = char
              result << char
              index += 1
            elsif char == "$"
              match = text[index..].match(/\A\$([A-Za-z_][\w.-]*)/)
              if match && bindings.key?(match[1])
                result << bindings[match[1]]
                index += match[0].length
              else
                result << char
                index += 1
              end
            else
              result << char
              index += 1
            end
          end
          result
        end

        def xpath_string_literal(value)
          text = value.to_s
          return "''" if text.empty?
          return "'#{text}'" unless text.include?("'")
          return "\"#{text}\"" unless text.include?('"')

          pieces = text.split("'", -1).map { |part| "'#{part}'" }
          "concat(#{pieces.join(%q{, "'", })})"
        end

        def strip_comments(text)
          text.gsub(/\(:.*?:\)/m, " ")
        end

        def strip_outer_parens(text)
          current = text
          loop do
            stripped = current.strip
            break stripped unless stripped.start_with?("(")

            close = matching_close_index(stripped, 0)
            break stripped unless close == stripped.length - 1

            current = stripped[1...-1]
          end
        end

        def matching_close_index(text, open_index)
          stack = []
          quote = nil
          index = open_index
          while index < text.length
            char = text[index]
            if quote
              quote = nil if char == quote
            elsif QUOTES.include?(char)
              quote = char
            elsif OPEN_BRACKETS.include?(char)
              stack << char
            elsif CLOSE_BRACKETS.include?(char)
              opening = char == ")" ? "(" : "["
              return nil unless stack.last == opening

              stack.pop
              return index if stack.empty?
            end
            index += 1
          end
          nil
        end

        def find_top_level_keyword(text, keyword, start_index)
          depth = 0
          quote = nil
          index = start_index
          while index < text.length
            char = text[index]
            if quote
              quote = nil if char == quote
              index += 1
              next
            end
            if QUOTES.include?(char)
              quote = char
              index += 1
              next
            end
            if OPEN_BRACKETS.include?(char)
              depth += 1
            elsif CLOSE_BRACKETS.include?(char)
              depth -= 1
            end
            if depth.zero? && keyword_at?(text, index, keyword)
              return [index, index + keyword.length]
            end

            index += 1
          end
          nil
        end

        def keyword_at?(text, index, keyword)
          return false unless text[index, keyword.length] == keyword

          previous_char = index.zero? ? nil : text[index - 1]
          next_char = text[index + keyword.length]
          !word_char?(previous_char) && !word_char?(next_char)
        end

        def word_char?(char)
          char&.match?(/[A-Za-z0-9_]/)
        end

        def split_top_level_keyword(text, keyword)
          parts = []
          start = 0
          depth = 0
          quote = nil
          index = 0
          while index < text.length
            char = text[index]
            if quote
              quote = nil if char == quote
              index += 1
              next
            end
            if QUOTES.include?(char)
              quote = char
              index += 1
              next
            end
            if OPEN_BRACKETS.include?(char)
              depth += 1
            elsif CLOSE_BRACKETS.include?(char)
              depth -= 1
            end
            if depth.zero? && keyword_at?(text, index, keyword)
              parts << text[start...index].strip
              index += keyword.length
              start = index
              next
            end
            index += 1
          end
          parts << text[start..].to_s.strip
          parts
        end

        def split_top_level_operator(text, operator)
          parts = []
          start = 0
          depth = 0
          quote = nil
          index = 0
          while index < text.length
            char = text[index]
            if quote
              quote = nil if char == quote
              index += 1
              next
            end
            if QUOTES.include?(char)
              quote = char
              index += 1
              next
            end
            if OPEN_BRACKETS.include?(char)
              depth += 1
            elsif CLOSE_BRACKETS.include?(char)
              depth -= 1
            end
            if depth.zero? && text[index, operator.length] == operator
              parts << text[start...index].strip
              index += operator.length
              start = index
              next
            end
            index += 1
          end
          parts << text[start..].to_s.strip
          parts
        end

        def xpath_eval(node, expression, namespaces)
          selected = namespaces_for(expression, namespaces)
          if node.is_a?(Moxml::Attribute) && absolute_xpath?(expression)
            owner = node.parent
            if owner.is_a?(Moxml::Element)
              rewritten = rewrite_attribute_context_dots(expression, node)
              return owner.xpath(rewritten, namespaces_for(rewritten,
                                                           namespaces))
            end
          end
          node.xpath(expression, selected)
        rescue StandardError => e
          raise UnsupportedExpression, "#{e.class}: #{e.message}"
        end

        # Bind only the prefixes the expression actually references:
        # the leptris adapter routes any non-empty namespace map to the
        # Ruby XPath engine, which (moxml 0.6.56) mis-evaluates absolute
        # paths over attribute nodes — the adapter's native path with an
        # empty map is the correct lane for unprefixed expressions.
        def namespaces_for(expression, namespaces)
          return {} if namespaces.nil? || namespaces.empty?

          unquoted = strip_quoted_text(expression.to_s)
          prefixes = unquoted.scan(/(?<![\w:-])([A-Za-z_][\w.-]*):(?!:)/)
            .flatten.uniq
          return {} if prefixes.empty?

          selected = {}
          namespaces.each do |prefix, uri|
            selected[prefix.to_s] = uri if prefixes.include?(prefix.to_s)
          end
          selected
        end

        def strip_quoted_text(text)
          result = +""
          quote = nil
          text.each_char do |char|
            if quote
              quote = nil if char == quote
            elsif QUOTES.include?(char)
              quote = char
              result << " "
            else
              result << char
            end
          end
          result
        end

        # Absolute paths from an attribute context evaluate from the
        # owner element (the Moxml reference engine loses the document
        # from an attribute node); top-level `.` references are rebased
        # onto the attribute itself.
        def absolute_xpath?(expression)
          expression.include?("//") ||
            expression.match?(%r{(?:\A|[\s(,|])/[A-Za-z*@]}) ||
            expression.match?(/\b(?:ancestor|ancestor-or-self|parent|root)\b/)
        end

        def rewrite_attribute_context_dots(expression, attribute)
          attribute_path = relative_attribute_expression(attribute)
          result = +""
          quote = nil
          bracket_depth = 0
          index = 0
          while index < expression.length
            char = expression[index]
            if quote
              result << char
              quote = nil if char == quote
            elsif QUOTES.include?(char)
              quote = char
              result << char
            elsif char == "["
              bracket_depth += 1
              result << char
            elsif char == "]"
              bracket_depth -= 1 if bracket_depth.positive?
              result << char
            elsif char == "." && bracket_depth.zero? &&
                expression[index - 1] != "." &&
                expression[index + 1] != "." &&
                !digit_at?(expression, index - 1) &&
                !digit_at?(expression, index + 1)
              result << attribute_path
            else
              result << char
            end
            index += 1
          end
          result
        end

        def relative_attribute_expression(attribute)
          name = attribute.name.to_s.split(":").last
          uri = attribute.namespace&.uri.to_s
          if uri.nil? || uri.empty?
            "@#{name}"
          else
            "@*[local-name()=#{xpath_string_literal(name)}]" \
              "[namespace-uri()=#{xpath_string_literal(uri)}]"
          end
        end

        def digit_at?(text, index)
          return false if index.negative? || index >= text.length

          text[index].match?(/\d/)
        end

        def xpath_boolean(result)
          return result if [true, false].include?(result)
          return !result.empty? if result.is_a?(Moxml::NodeSet)
          return !result.empty? if result.is_a?(Array)
          return !result.zero? if result.is_a?(Numeric)
          return !result.empty? if result.is_a?(String)

          !result.nil?
        end

        def xpath_string(result)
          return result.to_s if result.is_a?(String) ||
            result.is_a?(Numeric) || result == true || result == false

          if result.is_a?(Moxml::NodeSet)
            first = result.first
            return node_string(first) if first

            return ""
          end
          if result.is_a?(Array)
            return result.empty? ? "" : node_string(result.first)
          end

          result.to_s
        end

        def node_string(node)
          if node.is_a?(Moxml::Attribute)
            node.value.to_s
          elsif node.is_a?(Moxml::Element)
            node.text.to_s
          else
            node.to_s
          end
        end

        # ---- absolute node paths (used for locations and current()) ----

        def absolute_path(node)
          return attribute_path(node) if node.is_a?(Moxml::Attribute)
          return "/" unless node.is_a?(Moxml::Element)

          segments = []
          current = node
          while current.is_a?(Moxml::Element)
            segments.unshift(element_segment(current))
            current = current.parent
          end
          "/#{segments.join('/')}"
        end

        def attribute_path(attribute)
          owner = attribute.parent
          base = owner.is_a?(Moxml::Element) ? absolute_path(owner) : ""
          name = attribute.name.to_s.split(":").last
          uri = attribute.namespace&.uri.to_s
          if uri.nil? || uri.empty?
            "#{base}/@#{name}"
          else
            "#{base}/@*[local-name()=#{xpath_string_literal(name)}]" \
              "[namespace-uri()=#{xpath_string_literal(uri)}]"
          end
        end

        def element_segment(node)
          name = node.name.to_s
          uri = node.namespace&.uri.to_s
          parent = node.parent
          position = 1
          if parent && (parent.is_a?(Moxml::Element) ||
              parent.is_a?(Moxml::Document))
            siblings = parent.children.select do |sibling|
              sibling.is_a?(Moxml::Element) &&
                sibling.name.to_s == name &&
                sibling.namespace&.uri.to_s == uri
            end
            found = siblings.index do |sibling|
              sibling.native.equal?(node.native)
            end
            position = found ? found + 1 : 1
          end
          if uri.nil? || uri.empty?
            "#{name}[#{position}]"
          else
            "*[local-name()=#{xpath_string_literal(name)}]" \
              "[namespace-uri()=#{xpath_string_literal(uri)}][#{position}]"
          end
        end
      end
    end
  end
end
