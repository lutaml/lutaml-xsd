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
          include EngineBacked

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

            entries = repository.assertion_entries_for_declaration(
              schema_element,
            )
            engine_active = validation_engine&.supported?
            entries.each do |entry|
              assertion = entry.assertion
              next unless repository.vc_included?(assertion)

              test = assertion.test.to_s
              if test.match?(EXTERNAL_DOCUMENT_FUNCTION)
                report_error(
                  collector,
                  code: "assertion_document_function_unavailable",
                  message: "Assertion test calls an external-document " \
                           "function that is unavailable during " \
                           "validation: #{test}",
                  location: xml_element.xpath,
                  context: { element: xml_element.name, test: test },
                )
                next
              end
              next if engine_active

              evaluate_without_engine(
                xml_element, schema_element, assertion, collector,
                repository, simple_facet: entry.simple_facet
              )
            end
          end

          private

          def evaluate_without_engine(xml_element, schema_element, assertion,
                                      collector, repository, simple_facet:)
            evaluator = AssertionEvaluator.new(
              xml_element, assertion, schema_element, repository,
              simple_facet: simple_facet
            )
            return if evaluator.evaluate

            report_error(
              collector,
              code: "assertion_failed",
              message: "Assertion failed: #{assertion.test}",
              location: xml_element.xpath,
              context: {
                element: xml_element.name,
                test: assertion.test.to_s,
              },
            )
          rescue AssertionEvaluator::UnsupportedAssertion => e
            report_error(
              collector,
              code: "assertion_evaluation_unavailable",
              message: "Assertion could not be evaluated without a " \
                       "native XSD 1.1 engine: #{assertion.test} (#{e.message})",
              location: xml_element.xpath,
              context: {
                element: xml_element.name,
                test: assertion.test.to_s,
              },
            )
          end
        end
      end
    end
  end
end
