# frozen_string_literal: true

module Lutaml
  module Xsd
    module Validation
      module Rules
        # AssertionValidationRule enforces the XSD 1.1 assertion
        # constraint the native engine under-reports: an assertion
        # XPath expression cannot call the external-document functions
        # (fn:doc / fn:document / fn:collection). Those calls fail
        # during evaluation, so an element constrained by such an
        # assertion is invalid (assert011).
        class AssertionValidationRule < ValidationRule
          EXTERNAL_DOCUMENT_FUNCTION =
            /\b(?:doc|document|collection|doc-available|collection-available)\s*\(/

          def category
            :constraint
          end

          def description
            "Validates assertion XPaths avoid unavailable external-document functions"
          end

          def validate(xml_element, schema_element, collector,
                       repository: nil)
            return unless repository
            return unless
              schema_element.is_a?(Lutaml::Xml::Schema::Xsd::Element)

            assertions = repository.assertions_for_declaration(schema_element)
            assertions.each do |assertion|
              test = assertion.test.to_s
              next unless test.match?(EXTERNAL_DOCUMENT_FUNCTION)

              report_error(
                collector,
                code: "assertion_document_function_unavailable",
                message: "Assertion test calls an external-document " \
                         "function that is unavailable during " \
                         "validation: #{test}",
                location: xml_element.xpath,
                context: { element: xml_element.name, test: test },
              )
            end
          end
        end
      end
    end
  end
end
