# frozen_string_literal: true

require "moxml"

module Lutaml
  module Xsd
    module Spa
      # Sanitizes xsdvi-generated SVG before embedding it in the SPA.
      # Parses the SVG and structurally removes XML/doctype declarations
      # (via element serialization), scripts, embedded foreign content,
      # event-handler attributes and script URLs. Fails closed on input
      # that cannot be parsed as XML.
      module SvgSanitizer
        FORBIDDEN_ELEMENTS = %w[
          script title foreignObject iframe object embed
        ].freeze
        SCRIPT_PREFIXES = ["javascript:", "vbscript:", "data:text/html"].freeze

        module_function

        def sanitize(svg_content)
          document = Moxml::Context.new.parse(svg_content)
          root = document.root
          return "" unless root

          sanitize_element(root)
          root.to_xml
        rescue StandardError
          ""
        end

        def sanitize_element(element)
          remove_dangerous_attributes(element)
          element.children.to_a.each do |child|
            next unless child.is_a?(Moxml::Element)

            name = child.name.to_s
            if name == "a"
              unwrap_anchor(child)
            elsif FORBIDDEN_ELEMENTS.include?(name)
              child.remove
            else
              sanitize_element(child)
            end
          end
        end

        def unwrap_anchor(anchor)
          anchor.children.to_a.each { |child| anchor.before(child) }
          anchor.remove
        end

        def remove_dangerous_attributes(element)
          element.attributes.to_a.each do |attribute|
            local = attribute.name.to_s.split(":").last.to_s
            if local.downcase.start_with?("on") ||
                script_url?(attribute.value.to_s)
              attribute.remove
            end
          end
        end

        def script_url?(value)
          normalized = value.downcase.delete(" \t\r\n")
          SCRIPT_PREFIXES.any? { |prefix| normalized.start_with?(prefix) }
        end
      end
    end
  end
end
