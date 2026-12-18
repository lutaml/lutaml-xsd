# frozen_string_literal: true

require "moxml"

module Lutaml
  module Xsd
    module Validation
      # A parsed ISO Schematron (ISO/IEC 19757-3) ruleset: patterns,
      # rules, assertions/reports, namespace bindings and let
      # variables. Supports the schema/ns/let/pattern/rule/assert/
      # report surface; abstract patterns, phases, include and
      # diagnostics are recorded as unsupported (ignored) by design.
      class SchematronRuleset
        SCHEMATRON_NAMESPACE = "http://purl.oclc.org/dsdl/schematron"
        XML_NAMESPACE = "http://www.w3.org/XML/1998/namespace"

        Pattern = Struct.new(:id, :rules, :lets, keyword_init: true)
        Rule = Struct.new(:context, :lets, :assertions, keyword_init: true)
        Assertion = Struct.new(:kind, :id, :test, :message, :role,
                               keyword_init: true)
        Let = Struct.new(:name, :value, keyword_init: true)

        attr_reader :title, :query_binding, :namespaces, :patterns, :lets,
                    :source_path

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
          @lets = []
          root = document.root
          return unless root

          parse_schema(root)
        end

        private

        def parse_schema(root)
          @title = child_text(root, "title")
          @query_binding = attribute_value(root, "queryBinding")
          child_elements(root).each do |child|
            case child.name.to_s
            when "ns"
              prefix = attribute_value(child, "prefix")
              uri = attribute_value(child, "uri")
              @namespaces[prefix] = uri.to_s if prefix && !prefix.empty?
            when "let"
              @lets << parse_let(child)
            when "pattern"
              @patterns << parse_pattern(child)
            end
          end
        end

        def parse_pattern(node)
          return nil if attribute_value(node, "abstract") == "true"

          rules = []
          lets = []
          child_elements(node).each do |child|
            case child.name.to_s
            when "rule"
              rules << parse_rule(child)
            when "let"
              lets << parse_let(child)
            end
          end
          Pattern.new(
            id: attribute_value(node, "id"),
            rules: rules,
            lets: lets,
          )
        end

        def parse_rule(node)
          assertions = []
          lets = []
          child_elements(node).each do |child|
            case child.name.to_s
            when "let"
              lets << parse_let(child)
            when "assert", "report"
              assertions << Assertion.new(
                kind: child.name.to_s.to_sym,
                id: attribute_value(child, "id"),
                test: attribute_value(child, "test").to_s.strip,
                message: normalize_message(child.text.to_s),
                role: attribute_value(child, "role"),
              )
            end
          end
          Rule.new(
            context: attribute_value(node, "context").to_s.strip,
            lets: lets,
            assertions: assertions,
          )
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
