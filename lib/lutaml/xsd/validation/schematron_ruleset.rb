# frozen_string_literal: true

require "moxml"

module Lutaml
  module Xsd
    module Validation
      # A parsed ISO Schematron (ISO/IEC 19757-3) ruleset: patterns,
      # rules, assertions/reports, namespace bindings, let variables,
      # phases, abstract patterns/rules, includes and diagnostics.
      class SchematronRuleset
        SCHEMATRON_NAMESPACE = "http://purl.oclc.org/dsdl/schematron"
        XML_NAMESPACE = "http://www.w3.org/XML/1998/namespace"

        Pattern = Struct.new(:id, :rules, :lets, :abstract, :extends,
                             keyword_init: true)
        Rule = Struct.new(:context, :lets, :assertions, :id, :abstract,
                          :extends, keyword_init: true)
        Assertion = Struct.new(:kind, :id, :test, :message, :role,
                               :diagnostics, :message_parts,
                               keyword_init: true)
        Let = Struct.new(:name, :value, keyword_init: true)
        Phase = Struct.new(:id, :active_patterns, :lets,
                           keyword_init: true)
        Diagnostic = Struct.new(:id, :message, :message_parts,
                                keyword_init: true)

        attr_reader :title, :query_binding, :namespaces, :patterns,
                    :abstract_patterns, :abstract_rules, :phases,
                    :default_phase, :diagnostics, :lets, :source_path

        class UnknownPhaseError < Error; end

        def self.load(path)
          content = Lutaml::Xsd::XmlEncoding.decode(File.read(path))
          parse(content, source_path: path)
        end

        def self.parse(content, source_path: nil)
          document = Moxml::Context.new.parse(content)
          new(document, source_path: source_path)
        end

        def initialize(document, source_path: nil)
          @source_path = source_path
          @title = nil
          @query_binding = nil
          @namespaces = { "xml" => XML_NAMESPACE }
          @patterns = []
          @abstract_patterns = {}
          @abstract_rules = {}
          @phases = {}
          @diagnostics = {}
          @lets = []
          @default_phase = nil
          @included_paths = Set.new
          root = document.root
          return unless root

          parse_schema(root)
          resolve_extensions
        end

        # Patterns active for a phase (nil = defaultPhase when declared,
        # otherwise all concrete patterns).
        #
        # @param phase_id [String, nil]
        # @return [Array<Pattern>]
        def patterns_for_phase(phase_id = nil)
          selected = phase_id.to_s.empty? ? @default_phase : phase_id
          return @patterns if selected.to_s.empty?

          phase = @phases[selected.to_s]
          unless phase
            raise UnknownPhaseError, "Unknown Schematron phase: #{selected}"
          end

          return [] if phase.active_patterns.empty?

          @patterns.select { |pattern| phase.active_patterns.include?(pattern.id) }
        end

        def phase_lets(phase_id = nil)
          selected = phase_id.to_s.empty? ? @default_phase : phase_id
          return [] if selected.to_s.empty?

          phase = @phases[selected.to_s]
          phase ? phase.lets : []
        end

        private

        def parse_schema(root, base_dir = nil)
          @title ||= child_text(root, "title")
          @query_binding ||= attribute_value(root, "queryBinding")
          default_phase = attribute_value(root, "defaultPhase")
          @default_phase ||= default_phase if default_phase
          child_elements(root).each do |child|
            parse_directive(child, base_dir)
          end
        end

        def parse_directive(child, base_dir)
          case child.name.to_s
          when "ns"
            prefix = attribute_value(child, "prefix")
            uri = attribute_value(child, "uri")
            @namespaces[prefix] = uri.to_s if prefix && !prefix.empty?
          when "let"
            @lets << parse_let(child)
          when "pattern"
            pattern = parse_pattern(child)
            if pattern.abstract
              @abstract_patterns[pattern.id.to_s] = pattern
            else
              @patterns << pattern
            end
          when "phase"
            phase = parse_phase(child)
            @phases[phase.id.to_s] = phase if phase.id
          when "diagnostics"
            parse_diagnostics(child)
          when "include"
            parse_include(child, base_dir)
          end
        end

        def parse_include(node, base_dir)
          href = attribute_value(node, "href").to_s
          return if href.empty?

          base = base_dir || (@source_path && File.dirname(@source_path)) || "."
          path = File.expand_path(href, base)
          return unless File.exist?(path)
          return if @included_paths.include?(path)

          @included_paths.add(path)
          content = Lutaml::Xsd::XmlEncoding.decode(File.read(path))
          document = Moxml::Context.new.parse(content)
          root = document.root
          return unless root

          if root.name.to_s == "schema"
            parse_schema(root, File.dirname(path))
          else
            parse_directive(root, File.dirname(path))
          end
        end

        def parse_pattern(node)
          abstract = attribute_value(node, "abstract") == "true"
          rules = []
          lets = []
          extends = []
          child_elements(node).each do |child|
            case child.name.to_s
            when "rule"
              rule = parse_rule(child)
              if rule.abstract
                @abstract_rules[rule.id.to_s] = rule if rule.id
              else
                rules << rule
              end
            when "let"
              lets << parse_let(child)
            when "extends"
              extends << parse_extends(child)
            end
          end
          Pattern.new(
            id: attribute_value(node, "id"),
            rules: rules,
            lets: lets,
            abstract: abstract,
            extends: extends,
          )
        end

        def parse_rule(node)
          assertions = []
          lets = []
          extends = []
          child_elements(node).each do |child|
            case child.name.to_s
            when "let"
              lets << parse_let(child)
            when "extends"
              extends << parse_extends(child)
            when "assert", "report"
              assertions << parse_assertion(child)
            end
          end
          Rule.new(
            context: attribute_value(node, "context").to_s.strip,
            lets: lets,
            assertions: assertions,
            id: attribute_value(node, "id"),
            abstract: attribute_value(node, "abstract") == "true",
            extends: extends,
          )
        end

        def parse_extends(node)
          {
            rule: attribute_value(node, "rule"),
            pattern: attribute_value(node, "pattern"),
          }
        end

        def parse_assertion(node)
          parts = parse_message_parts(node)
          diagnostics = attribute_value(node, "diagnostics").to_s
            .split(/\s+/).reject(&:empty?)
          Assertion.new(
            kind: node.name.to_s.to_sym,
            id: attribute_value(node, "id"),
            test: attribute_value(node, "test").to_s.strip,
            message: normalize_message(node.text.to_s),
            message_parts: parts,
            role: attribute_value(node, "role"),
            diagnostics: diagnostics,
          )
        end

        def parse_phase(node)
          active = []
          lets = []
          child_elements(node).each do |child|
            case child.name.to_s
            when "active"
              pattern_id = attribute_value(child, "pattern")
              active << pattern_id if pattern_id
            when "let"
              lets << parse_let(child)
            end
          end
          Phase.new(
            id: attribute_value(node, "id"),
            active_patterns: active,
            lets: lets,
          )
        end

        def parse_diagnostics(node)
          child_elements(node).each do |child|
            next unless child.name.to_s == "diagnostic"

            id = attribute_value(child, "id").to_s
            next if id.empty?

            parts = parse_message_parts(child)
            @diagnostics[id] = Diagnostic.new(
              id: id,
              message: normalize_message(child.text.to_s),
              message_parts: parts,
            )
          end
        end

        def parse_message_parts(node)
          parts = []
          node.children.each do |child|
            if child.is_a?(Moxml::Element)
              case child.name.to_s
              when "value-of"
                parts << [:value_of, attribute_value(child, "select").to_s]
              when "name"
                parts << [:name, nil]
              else
                parts.concat(parse_message_parts(child))
              end
            elsif child.is_a?(Moxml::Text) || child.is_a?(Moxml::Cdata)
              parts << [:text, child.text.to_s]
            end
          end
          parts
        end

        # Merge abstract rule and abstract pattern extensions into the
        # concrete patterns/rules (after all includes/definitions
        # parsed).
        def resolve_extensions
          @patterns.each do |pattern|
            extended_rules = []
            extended_lets = []
            Array(pattern.extends).each do |extension|
              if extension[:pattern]
                base = @abstract_patterns[extension[:pattern].to_s]
                next unless base

                extended_rules.concat(deep_copy_rules(base.rules))
                extended_lets.concat(Array(base.lets))
              elsif extension[:rule]
                rule = @abstract_rules[extension[:rule].to_s]
                extended_rules << rule if rule
              end
            end
            pattern.rules = (extended_rules + pattern.rules)
              .map { |rule| resolve_rule(rule) }
            pattern.lets = extended_lets + pattern.lets
          end
        end

        def resolve_rule(rule, seen = [])
          return rule unless rule
          return rule if seen.include?(rule.object_id)

          seen = seen + [rule.object_id]
          ancestry = Array(rule.extends).filter_map do |extension|
            next unless extension[:rule]

            base = @abstract_rules[extension[:rule].to_s]
            base ? resolve_rule(base, seen) : nil
          end
          return rule if ancestry.empty?

          context = rule.context.to_s
          if context.empty?
            context = ancestry.reverse.map(&:context).find do |candidate|
              candidate.to_s.match?(/\S/)
            end.to_s
          end
          Rule.new(
            context: context,
            lets: ancestry.flat_map { |base| Array(base.lets) } + Array(rule.lets),
            assertions: ancestry.flat_map { |base| Array(base.assertions) } +
              Array(rule.assertions),
            id: rule.id,
            abstract: rule.abstract,
            extends: rule.extends,
          )
        end

        def deep_copy_rules(rules)
          Array(rules).map(&:dup)
        end

        def parse_let(node)
          Let.new(
            name: attribute_value(node, "name").to_s,
            value: attribute_value(node, "value").to_s.strip,
          )
        end

        def child_elements(node)
          node.children.select { |child| child.is_a?(Moxml::Element) }
        end

        def child_text(node, name)
          child = child_elements(node).find { |c| c.name.to_s == name }
          child ? normalize_message(child.text.to_s) : nil
        end

        def attribute_value(node, name)
          attr = node.attributes.find do |candidate|
            candidate.name.to_s.split(":").last == name
          end
          attr&.value&.to_s
        end

        def normalize_message(text)
          text.strip.gsub(/\s+/, " ")
        end
      end
    end
  end
end
