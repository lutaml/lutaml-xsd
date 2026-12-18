# frozen_string_literal: true

module Lutaml
  module Xsd
    module Validation
      module Rules
        # Document-scoped ISO Schematron plugin rule: evaluates the
        # configured Schematron rulesets against the whole instance
        # document and publishes assert failures / report firings with
        # the same ValidationError shape as the XSD rules.
        class SchematronRule < ValidationRule
          attr_reader :rulesets

          def initialize(options = {})
            super
            @phase = options[:phase] || options[:schematron_phase]
            paths = options[:rulesets] || options[:schematron_rulesets] || []
            @rulesets = Array(paths).map do |entry|
              if entry.is_a?(SchematronRuleset)
                entry
              else
                SchematronRuleset.load(entry.to_s)
              end
            end
          end

          def category
            :constraint
          end

          def description
            "Evaluates ISO Schematron assertion and report rulesets"
          end

          def document_scoped?
            true
          end

          def validate(_xml_element, _schema_element, _collector,
                       repository: nil)
            # Document-scoped: ValidationJob calls validate_document once
            # per instance instead of per element.
          end

          def validate_document(document, collector, repository: nil)
            SchematronEvaluator.new(
              @rulesets, repository: repository, phase: @phase
            ).evaluate(document, collector)
          end
        end
      end
    end
  end
end
