# frozen_string_literal: true

module Lutaml
  module Xsd
    module Validation
      autoload :ContentModelMatcher,
               "lutaml/xsd/validation/content_model_matcher"
      autoload :AssertionEvaluator,
               "lutaml/xsd/validation/assertion_evaluator"
      autoload :CtaConditionEvaluator,
               "lutaml/xsd/validation/cta_condition"
      autoload :EffectiveOpenContent,
               "lutaml/xsd/validation/effective_open_content"
      autoload :EngineContext, "lutaml/xsd/validation/engine_context"
      autoload :EngineBacked, "lutaml/xsd/validation/engine_backed"
      autoload :HintedSchemaRepository,
               "lutaml/xsd/validation/hinted_schema_repository"
      autoload :OccurrenceProductGuard,
               "lutaml/xsd/validation/occurrence_product_guard"
      autoload :SchemaLocationExtractor,
               "lutaml/xsd/validation/schema_location_extractor"
      autoload :SchemaLocationHints,
               "lutaml/xsd/validation/schema_location_hints"
      autoload :SchematronEvaluator,
               "lutaml/xsd/validation/schematron_evaluator"
      autoload :SchematronRuleset,
               "lutaml/xsd/validation/schematron_ruleset"
      autoload :ValueSpace, "lutaml/xsd/validation/value_space"
      autoload :ValidationConfiguration,
               "lutaml/xsd/validation/validation_configuration"
      autoload :VersionInclusion, "lutaml/xsd/validation/version_inclusion"
      autoload :WildcardScope, "lutaml/xsd/validation/wildcard_scope"
      autoload :XmlBuiltins, "lutaml/xsd/validation/xml_builtins"
      autoload :XsiType, "lutaml/xsd/validation/xsi_type"

      module Rules
        autoload :AssertionValidationRule,
                 "lutaml/xsd/validation/rules/assertion_validation_rule"
        autoload :SchematronRule,
                 "lutaml/xsd/validation/rules/schematron_rule"
      end
    end

    autoload :XmlEncoding, "lutaml/xsd/xml_encoding"
  end
end
