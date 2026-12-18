# frozen_string_literal: true

require_relative "validation_result"
require_relative "validation_error"
require_relative "xml_navigator"
require_relative "result_collector"
require_relative "rule_engine"
require_relative "unique_particle_attribution"

module Lutaml
  module Xsd
    module Validation
      # ValidationJob executes the validation workflow
      #
      # This class implements the Command pattern to execute XML validation
      # against XSD schemas. It coordinates the validation process through
      # multiple phases: XML parsing, structure validation, type validation,
      # and constraint validation.
      #
      # @example Execute a validation job
      #   job = ValidationJob.new(
      #     xml_content: "<root>...</root>",
      #     repository: schema_repository,
      #     rule_registry: rule_registry,
      #     config: configuration
      #   )
      #   result = job.execute
      class ValidationJob
        # The engine's marker for the XSD 1.0 one-ID-per-element rule —
        # arbitrates out under a 1.1 schema dialect.
        ONE_ID_PER_ELEMENT_MARKER = /XSD 1\.0 one-ID-per-element/

        # The engine's attribute-wildcard rejection names its attribute
        # right after "attribute " (wild083's notQName finding).
        ENGINE_WILDCARD_ATTRIBUTE =
          /\Aattribute (.+?) is disallowed by a wildcard/
        # The engine's strict undeclared-attribute re-check (moxml#510
        # family): the attribute clause follows the element prefix.
        ENGINE_STRICT_ATTRIBUTE =
          /attribute ['"](.+?)['"]: not declared \(strict\)/
        # The engine's builtin lexical rejection — arbitrable against
        # the Ruby value space for XML 1.1 documents, whose lexical
        # surfaces the engine's tables lag (XmlVersions family).
        ENGINE_LEXICAL_MARKER = /lexical value does not match its type/
        # The engine findings carry no structured location for these
        # shapes; the element NAME leads the message.
        ENGINE_ELEMENT_NAME = /\Aelement ['"]([^'"]+)['"] @/
        # The engine's content-model rejection shapes (native validate).
        ENGINE_CONTENT_MARKER =
          /children do not match the content model|content model is empty/
        # The engine's xsi:nil rejection — arbitrable when the
        # declaration IS nillable on the Ruby surface (the engine's
        # nillable check misses nillable spellings, all004.v02).
        ENGINE_NILLABLE_MARKER = /is not nillable but carries xsi:nil/

        # The engine's CTA rejection when its XPath evaluation selects
        # the xs:error fallback — arbitrable against the Ruby CTA
        # selection, which has the document base URI the engine lacks
        # (cta0021).
        ENGINE_CTA_ERROR_MARKER =
          /conditional type assignment selected xs:error/

        # The engine's generic assertion-facet failure — arbitrable
        # when the declaration carries no assertion anywhere in its
        # type chain (the phantom assertion on fixed-valued union
        # elements, stE069 / leptris-ruby#713).
        ENGINE_ASSERTION_FACET_MARKER = /assertion facet failed/

        # The engine rejects an ENTITY value that names no unparsed
        # entity declared in a DTD; the schema-aware suite reads the
        # lexical space alone (s3_3_4v05). Arbitrable for declara-
        # tions whose type is xs:ENTITY/ENTITIES.
        ENGINE_ENTITY_MARKER =
          /does not name a declared unparsed entity/

        # The engine evaluates an xs:assert whose vc: condition excludes
        # it from the assessment dialect (vc001's vc:minVersion=1.1
        # assertion under the 1.0 reading; vc024's vc:facetAvailable
        # assertion facet).
        ENGINE_ASSERTION_DETAIL =
          /\Aassertion '([^']+)': (.*)\z/m

        # The engine rejects an xsi:type lexical carrying surrounding
        # whitespace (the QName whitespace collapse the engine skips);
        # arbitrable when the Ruby namespace-aware resolution succeeds.
        ENGINE_XSI_TYPE_PREFIX_MARKER =
          /xsi:type prefix is not bound in the instance/

        # Container classes and their member accessors, for the
        # contains-all? walk (both model families).
        ALL_WALK_MEMBER_KINDS = {
          Lutaml::Xml::Schema::Xsd::ComplexType => %i[
            sequence choice all group
          ],
          Lutaml::Xml::Schema::Xsd::ExtensionComplexContent => %i[
            sequence choice all group
          ],
          Lutaml::Xml::Schema::Xsd::RestrictionComplexContent => %i[
            sequence choice all group
          ],
          Lutaml::Xml::Schema::Xsd::Sequence => %i[
            element any sequence choice group
          ],
          Lutaml::Xml::Schema::Xsd::Choice => %i[
            element any sequence choice group
          ],
          Lutaml::Xml::Schema::Xsd::All => %i[element any],
          Lutaml::Xsd::Sequence => %i[element any sequence choice group],
          Lutaml::Xsd::Choice => %i[element any sequence choice group],
          Lutaml::Xsd::All => %i[element any],
        }.freeze

        # Facet readers every simple-type restriction model declares;
        # a chain with ANY of these set is not a pure-pattern chain.
        PATTERN_CHAIN_EXCLUDED_FACETS = %i[
          length min_length max_length enumeration total_digits
          fraction_digits min_scale max_scale min_inclusive
          max_inclusive min_exclusive max_exclusive
        ].freeze

        # The same exclusion for name-family restrictions: enumeration
        # is a valid-name-set facet the Ruby value space evaluates
        # exactly (the engine's Unicode tables lag).
        NAME_FAMILY_EXCLUDED_FACETS = (
          PATTERN_CHAIN_EXCLUDED_FACETS - [:enumeration]
        ).freeze

        # Initialize a new ValidationJob
        #
        # @param xml_content [String] The XML content to validate
        # @param repository [SchemaRepository] The schema repository
        # @param rule_registry [RuleRegistry] Registry of validation rules
        # @param config [ValidationConfiguration] Validation configuration
        # @param instance_base [String, nil] directory the instance was
        #   read from — when given, xsi:schemaLocation /
        #   xsi:noNamespaceSchemaLocation hints that resolve layer over
        #   the package repository; without it hints are ignored
        # @param document_base_uri [String, nil] the instance document's
        #   base URI (used by base-uri() in CTA conditions)
        #
        # @raise [ArgumentError] if required parameters are missing
        def initialize(xml_content:, repository:, rule_registry:, config:,
                       instance_base: nil, document_base_uri: nil,
                       engine_context: nil)
          @xml_content = XmlEncoding.decode(xml_content)
          @provided_engine_context = engine_context
          @instance_base = instance_base
          @document_base_uri = document_base_uri
          # Instance-hinted schemas (xsi:schemaLocation) layer over the
          # package when the caller provides the instance's directory —
          # relative hints never resolve against the working directory.
          if @instance_base
            hinted = HintedSchemaRepository.from_hints(
              repository, xml_content, @instance_base
            )
            repository = hinted if hinted
          end
          @repository = VersionInclusion.filtered(
            repository, config&.schema_version
          )
          @rule_registry = rule_registry
          # The dialect shapes rule behavior (XSD 1.1's per-element ID
          # confinement, the 1.1 wildcard semantics); rules receive it
          # from the configuration.
          @rule_registry.all_rules(enabled_only: false).each do |rule|
            next unless rule.is_a?(Rules::IdUniquenessRule) ||
              rule.is_a?(Rules::AttributeValidationRule)

            rule.schema_version = config&.schema_version
          end
          @config = config
          @result_collector = ResultCollector.new(config)
          @navigator = nil
          @document = nil
          @rule_engine = nil
        end

        # Execute the validation workflow
        #
        # Performs validation in the following order:
        # 1. Parse XML document
        # 2. Engine-native XSD validation (when the adapter provides one)
        # 3. Validate structure (elements, namespaces)
        # 4. Validate types (simple and complex types)
        # 5. Validate constraints (occurrences, identity constraints)
        #
        # @return [ValidationResult] The complete validation result
        def execute
          return early_result if should_stop_early?

          parse_xml
          return result_from_collector if should_stop_after_parse?

          validate_root_declaration
          run_engine_validation if @config.feature_enabled?(:engine_validation)
          run_upa_validation if @config.feature_enabled?(:validate_upa)
          validate_structure if @config.feature_enabled?(:validate_types)
          return result_from_collector if should_stop_after_structure?

          validate_types if @config.feature_enabled?(:validate_types)
          return result_from_collector if should_stop_after_types?

          validate_constraints if @config.feature_enabled?(:validate_occurrences)
          return result_from_collector if should_stop_after_constraints?

          validate_identity if @config.feature_enabled?(:validate_identity_constraints)
          validate_document_rules
          arbitrate_engine_findings
          arbitrate_version_findings

          result_from_collector
        end

        private

        # An instance whose root element is not declared by any schema in
        # the package can never be valid; surface it explicitly (the
        # engine's root-matching stays silent for unknown roots, and the
        # rule engine skips unresolved declarations by design). A root
        # carrying a RESOLVABLE xsi:type is assessed against that type
        # instead (addB187) — the check only fires when nothing anchors
        # the document.
        #
        # @return [void]
        def validate_root_declaration
          root = @document&.root_element
          return unless root

          resolver = SchemaDefinitionResolver.new(@repository)
          resolver.schema_version = @config&.schema_version
          return if resolver.resolve_strict(root.name, root.namespace_uri)
          return if overridable_root?(root, resolver)

          @result_collector.add_error(
            ValidationError.new(
              code: "element_not_allowed",
              message: "Root element '#{root.name}' is not declared by any " \
                       "schema in the package",
              severity: :error,
              location: root.xpath,
              context: {
                element: root.name,
                namespace: root.namespace_uri,
              },
            ),
          )
        rescue ResultCollector::StopValidationError
          # Stop validation if configured to stop on first error
        end

        # Whether the root anchors itself through xsi:type naming a type
        # the package defines (XSD assessment of an undeclared root with
        # an override).
        #
        # @return [Boolean]
        def overridable_root?(root, resolver)
          !XsiType.resolve(root, resolver).nil?
        end

        # Validate identity constraints (key/keyref/unique)
        #
        # @return [void]
        def validate_identity
          return unless @document && @rule_engine

          @rule_engine.execute_category(:identity, @document, @repository)
        rescue ResultCollector::StopValidationError
          # Stop validation if configured to stop on first error
        end

        # The engine's identity-unique check compares values LEXICALLY,
        # so its duplicate findings for a constraint the Ruby rule
        # evaluated clean are value-space false positives (idF012/013/
        # 014); its wildcard-field evaluation misses namespace-wildcard
        # fields, so its missing-field findings for an evaluated,
        # Ruby-clean constraint are false too (idL038/048/082/088). The
        # Ruby rule engine is authoritative for value spaces and field
        # presence — arbitrate both shapes out after the identity pass.
        # Findings for constraints the Ruby rule never evaluated stay
        # (the engine may see wider scopes).
        #
        # @return [void]
        def arbitrate_engine_findings
          arbitrate_engine_identity_findings
          arbitrate_engine_wildcard_findings
          arbitrate_engine_strict_attribute_findings
          arbitrate_engine_lexical_findings
          arbitrate_engine_content_findings
          arbitrate_engine_nillable_findings
          arbitrate_engine_cta_findings
          arbitrate_engine_assertion_facet_findings
          arbitrate_engine_xsi_type_findings
          arbitrate_engine_entity_findings
          arbitrate_engine_assertion_condition_findings
        end

        # The engine's assertion findings drop when the assertion's vc:
        # condition excludes it from the assessment dialect.
        #
        # @return [void]
        def arbitrate_engine_assertion_condition_findings
          return unless @document

          resolver = SchemaDefinitionResolver.new(@repository)
          resolver.schema_version = @config&.schema_version
          @result_collector.errors.reject! do |error|
            next false unless error.code == EngineContext::ENGINE_CODE

            match = error.message.match(ENGINE_ASSERTION_DETAIL)
            next false unless match

            name = match[1]
            test = match[2].strip
            elements = document_elements_named(name)
            next false if elements.empty?

            elements.all? do |element|
              declaration = resolver.resolve(element.name,
                                             element.namespace_uri)
              next false unless
                declaration.is_a?(Lutaml::Xml::Schema::Xsd::Element)

              assertions = resolver.assertions_for_declaration(declaration)
                .select { |assertion| assertion.test.to_s.strip == test }
              next false if assertions.empty?

              assertions.all? { |assertion| !resolver.vc_included?(assertion) }
            end
          end
        end

        # The engine's unparsed-entity reference finding drops for
        # declarations typed xs:ENTITY/xs:ENTITIES (the Ruby layer
        # enforces the lexical space only, like the suite).
        #
        # @return [void]
        def arbitrate_engine_entity_findings
          return unless @document
          # A document with a DOCTYPE internal subset has a DTD to
          # check unparsed-entity names against; the finding stands.
          return if @xml_content.include?("<!DOCTYPE")

          resolver = SchemaDefinitionResolver.new(@repository)
          resolver.schema_version = @config&.schema_version
          @result_collector.errors.reject! do |error|
            next false unless error.code == EngineContext::ENGINE_CODE
            next false unless error.message.match?(ENGINE_ENTITY_MARKER)

            name = error.message.match(ENGINE_ELEMENT_NAME)&.[](1)
            next false unless name

            elements = document_elements_named(name)
            next false if elements.empty?

            elements.all? do |element|
              declaration = resolver.resolve(element.name,
                                             element.namespace_uri)
              next false unless
                declaration.is_a?(Lutaml::Xml::Schema::Xsd::Element)

              entity_typed_declaration?(declaration, resolver)
            end
          end
        end

        # @return [Boolean]
        def entity_typed_declaration?(declaration, resolver)
          local = declaration.type.to_s.split(":").last
          return true if %w[ENTITY ENTITIES].include?(local)

          simple = declaration.simple_type
          return false unless simple

          (resolver.builtin_leaf_names(simple) &
            %w[ENTITY ENTITIES]).any?
        end

        # The engine's xsi:type-prefix rejection drops when the Ruby
        # namespace-aware QName resolution succeeds for every element
        # the finding names.
        #
        # @return [void]
        def arbitrate_engine_xsi_type_findings
          return unless @document

          resolver = SchemaDefinitionResolver.new(@repository)
          resolver.schema_version = @config&.schema_version
          @result_collector.errors.reject! do |error|
            next false unless error.code == EngineContext::ENGINE_CODE
            next false unless error.message.match?(
              ENGINE_XSI_TYPE_PREFIX_MARKER,
            )

            name = error.message.match(ENGINE_ELEMENT_NAME)&.[](1)
            next false unless name

            elements = document_elements_named(name)
            next false if elements.empty?

            elements.all? do |element|
              !XsiType.resolve(element, resolver).nil? ||
                !XsiType.builtin_reference(element).nil?
            end
          end
        end

        # The engine's generic assertion-facet rejection drops when the
        # element's declaration has no assertion facet anywhere in its
        # type chain — a phantom assertion (stE069).
        #
        # @return [void]
        def arbitrate_engine_assertion_facet_findings
          return unless @document

          resolver = SchemaDefinitionResolver.new(@repository)
          resolver.schema_version = @config&.schema_version
          @result_collector.errors.reject! do |error|
            next false unless error.code == EngineContext::ENGINE_CODE
            next false unless error.message.match?(
              ENGINE_ASSERTION_FACET_MARKER,
            )

            name = error.message.match(ENGINE_ELEMENT_NAME)&.[](1)
            next false unless name

            elements = document_elements_named(name)
            next false if elements.empty?

            elements.all? do |element|
              declarations = resolver.declarations_named(
                element.name, element.namespace_uri
              )
              next false if declarations.empty?

              declarations.all? do |declaration|
                resolver.assertions_for_declaration(declaration).empty?
              end
            end
          end
        end

        # The engine's xs:error CTA selection drops when the Ruby CTA
        # evaluation (which sees the document base URI) selects a real
        # type on every element the finding names.
        #
        # @return [void]
        def arbitrate_engine_cta_findings
          return unless @document

          rule = content_rule
          return unless rule

          resolver = SchemaDefinitionResolver.new(@repository)
          resolver.schema_version = @config&.schema_version
          @result_collector.errors.reject! do |error|
            next false unless error.code == EngineContext::ENGINE_CODE
            next false unless error.message.match?(ENGINE_CTA_ERROR_MARKER)

            name = error.message.match(ENGINE_ELEMENT_NAME)&.[](1)
            next false unless name

            elements = document_elements_named(name)
            next false if elements.empty?

            elements.all? do |element|
              declaration = resolver.resolve(element.name,
                                             element.namespace_uri)
              next false unless
                declaration.is_a?(Lutaml::Xml::Schema::Xsd::Element)

              selected = rule.cta_selected_type(
                element, declaration, resolver
              )
              selected && !cta_error_type?(selected)
            end
          end
        end

        # @return [Boolean]
        def cta_error_type?(type)
          type.is_a?(String) &&
            ValueSpace::BUILTIN_PREFIXES.include?(
              type.split(":").first,
            ) && type.split(":").last == "error"
        end

        # The engine's content-model rejections on newly-assessed
        # schemas arbitrate against the Ruby NFA: when the Ruby content
        # walk is completely clean on every element the finding's name
        # matches, the engine verdict is a false positive on the
        # all-optional/all-container shapes it mis-compiles
        # (Particles_w3c/particlesEa, Group_w3c/groupO004). The Ruby
        # matcher stays the structural authority.
        #
        # @return [void]
        def arbitrate_engine_content_findings
          return unless @document

          resolver = SchemaDefinitionResolver.new(@repository)
          resolver.schema_version = @config&.schema_version
          @group_walk_resolver = resolver
          @result_collector.errors.reject! do |error|
            next false unless error.code == EngineContext::ENGINE_CODE
            next false unless error.message.match?(ENGINE_CONTENT_MARKER)

            name = error.message.match(ENGINE_ELEMENT_NAME)&.[](1)
            next false unless name

            elements = document_elements_named(name)
            next false if elements.empty?

            # Two gates: the Ruby matcher must have ACCEPTED the
            # element's children in the real walk, and the content
            # model must contain an xs:all — the compositor the native
            # engine mis-compiles for all-optional members
            # (particlesEa/groupO004's false rejects). Every other
            # engine content finding stays: it is frequently the ONLY
            # detector (wildcard-strict shapes, CTA compositions,
            # redefine bodies).
            elements.all? do |element|
              next false unless
                @result_collector.content_accepted?(
                  content_rule.element_claim_key(element),
                )

              declaration = resolver.resolve(element.name,
                                             element.namespace_uri)
              model = declaration &&
                resolver.content_model_for(declaration)
              next false unless model

              # An effective openContent wildcard changes the child set
              # in ways the engine cannot see — its rejection may be
              # exactly about the wildcard-admitted child
              # (openContent/s3_4_1ii05).
              next false unless content_rule.effective_open_content(
                element, declaration, resolver
              ).nil?

              if content_model_contains_all?(model) &&
                  !model_has_wildcard?(model)
                next true
              end

              # xsi:type override onto a type derived from an
              # xs:redefine body: the engine's content model does not
              # compose the redefine-and-extension chain (Boeing ipo4).
              xsi_type_redefine_refuted?(element, resolver)
            end
          end
        end

        # @return [Boolean]
        def xsi_type_redefine_refuted?(element, resolver)
          return false unless XsiType.reference(element)

          type = XsiType.resolve(element, resolver)
          resolver.derives_from_redefined_type?(type)
        end

        # @return [Boolean]
        def content_model_contains_all?(model)
          return false if model.nil?

          contains_all?(model, {}.compare_by_identity)
        end

        # @return [Boolean]
        def model_has_wildcard?(model)
          return false if model.nil?

          has_wildcard?(model, {}.compare_by_identity)
        end

        # @return [Boolean]
        def has_wildcard?(particle, seen)
          return false if particle.nil? || seen.key?(particle)

          seen[particle] = true
          return true if particle.is_a?(Lutaml::Xsd::Any) ||
            particle.is_a?(Lutaml::Xml::Schema::Xsd::Any)

          members = nil
          if particle.is_a?(Lutaml::Xml::Schema::Xsd::Group)
            members = group_container_for_walk(particle)
          end
          if members.nil?
            member_kinds = ALL_WALK_MEMBER_KINDS.find do |klass, _|
              particle.is_a?(klass)
            end
            return false unless member_kinds

            members = member_kinds[1].flat_map do |kind|
              Array(particle.public_send(kind)).compact
            end
          end
          members.any? { |child| has_wildcard?(child, seen) }
        end

        # @return [Boolean]
        def contains_all?(particle, seen)
          return false if particle.nil? || seen.key?(particle)

          seen[particle] = true
          return true if particle.is_a?(Lutaml::Xsd::All) ||
            particle.is_a?(Lutaml::Xml::Schema::Xsd::All)

          members = nil
          if particle.is_a?(Lutaml::Xml::Schema::Xsd::Group)
            members = group_container_for_walk(particle)
          end
          if members.nil?
            member_kinds = ALL_WALK_MEMBER_KINDS.find do |klass, _|
              particle.is_a?(klass)
            end
            return false unless member_kinds

            members = member_kinds[1].flat_map do |kind|
              Array(particle.public_send(kind)).compact
            end
          end
          members.any? { |child| contains_all?(child, seen) }
        end

        # @return [Array, nil] nil when the group does not resolve
        def group_container_for_walk(group)
          local = (group.ref || group.name).to_s.split(":").last
          declaration = local && @group_walk_resolver&.resolve_group(local)
          return nil unless declaration

          container = Array(declaration.sequence).first ||
            Array(declaration.choice).first || Array(declaration.all).first
          container ? [container] : nil
        end

        # @return [Object]
        def content_rule
          @content_rule ||= @rule_registry.all_rules(enabled_only: false)
            .find { |r| r.is_a?(Rules::ContentModelValidationRule) }
        end

        # The engine's xsi:nil rejection drops when the declaration is
        # nillable on the Ruby surface — the engine's nillable check
        # misses nillable spellings (All/all004.v02).
        #
        # @return [void]
        def arbitrate_engine_nillable_findings
          return unless @document

          resolver = SchemaDefinitionResolver.new(@repository)
          resolver.schema_version = @config&.schema_version
          @result_collector.errors.reject! do |error|
            next false unless error.code == EngineContext::ENGINE_CODE
            next false unless error.message.match?(ENGINE_NILLABLE_MARKER)

            # The nillable finding spells its element in ANGLE brackets
            # (element <doc> is not nillable...) — the other findings
            # quote theirs.
            name = error.message.match(%r{\Aelement <([^>]+)>})&.[](1)
            next false unless name

            elements = document_elements_named(name)
            next false if elements.empty?

            elements.all? do |element|
              declaration = resolver.resolve(element.name,
                                             element.namespace_uri)
              declaration&.nillable.to_s.match?(/\A(true|1)\z/)
            end
          end
        end

        # @return [void]
        def arbitrate_engine_identity_findings
          evaluated = @rule_registry.rules_for_category(:identity)
            .find { |rule| rule.is_a?(Rules::IdentityConstraintsRule) }
            &.evaluated_constraints
          return unless evaluated

          @result_collector.errors.reject! do |error|
            next false unless error.code == EngineContext::ENGINE_CODE

            name = engine_constraint_name(error.message)
            !name.nil? && evaluated.include?(name)
          end
        end

        # The engine's attribute-wildcard findings arbitrate against the
        # Ruby decision: the native engine's wildcard semantics lag the
        # Ruby layer's (the 1.1 extension union among them), and the
        # Ruby rule engine stays authoritative for attribute admission.
        # A finding survives only when the Ruby admission also rejects
        # — or when the element or attribute cannot be re-assessed here.
        #
        # @return [void]
        def arbitrate_engine_wildcard_findings
          return unless @document

          rule = @rule_registry.all_rules(enabled_only: false)
            .find { |r| r.is_a?(Rules::AttributeValidationRule) }
          return unless rule

          resolver = SchemaDefinitionResolver.new(@repository)
          resolver.schema_version = @config&.schema_version
          @result_collector.errors.reject! do |error|
            next false unless error.code == EngineContext::ENGINE_CODE

            attribute = error.message.match(ENGINE_WILDCARD_ATTRIBUTE)&.[](1)
            next false unless attribute

            engine_wildcard_refuted_by_rules?(rule, resolver, error.location,
                                              attribute)
          end
        end

        # @return [Boolean]
        def engine_wildcard_refuted_by_rules?(rule, resolver, location,
                                              attribute_name)
          element = document_element_at(location)
          return false unless element

          xml_attr = element.attributes.find { |attr| attr.name == attribute_name }
          return false unless xml_attr

          rule.attribute_wildcard_admitted?(element, xml_attr, resolver)
        end

        # The engine's strict undeclared-attribute re-check runs from
        # the source document alone (single-file compile by
        # construction) and does not know the Ruby admission's full
        # surface — prohibited-inert declarations, alternative types,
        # and wildcards among them. The Ruby verdict arbitrates: every
        # element the finding's element NAME matches (the finding
        # carries no path) must admit the attribute.
        #
        # @return [void]
        def arbitrate_engine_strict_attribute_findings
          return unless @document

          resolver = SchemaDefinitionResolver.new(@repository)
          resolver.schema_version = @config&.schema_version
          @result_collector.errors.reject! do |error|
            next false unless error.code == EngineContext::ENGINE_CODE

            attribute = error.message.match(ENGINE_STRICT_ATTRIBUTE)&.[](1)
            next false unless attribute

            name = error.message.match(ENGINE_ELEMENT_NAME)&.[](1)
            next false unless name

            elements = document_elements_named(name)
            next false if elements.empty?

            elements.all? do |_element|
              resolver.prohibited_attribute_anywhere?(attribute)
            end
          end
        end

        # The engine's builtin lexical tables lag the XML 1.1 name
        # productions (XmlVersions family: astral NameChars, U+2070).
        # Under 1.1 assessment a lexical rejection arbitrates against
        # the Ruby type rule — ONLY for XML-NAME-family types (the
        # productions our tables implement exactly): a value-space
        # finding on numeric/temporal/list/union types survives, since
        # the Ruby lane's coverage there is partial. The re-run must be
        # completely clean on EVERY element the finding's name matches.
        #
        # @return [void]
        def arbitrate_engine_lexical_findings
          return unless @document

          rule = @rule_registry.all_rules(enabled_only: false)
            .find { |r| r.is_a?(Rules::TypeValidationRule) }
          return unless rule

          resolver = SchemaDefinitionResolver.new(@repository)
          resolver.schema_version = @config&.schema_version
          @result_collector.errors.reject! do |error|
            next false unless error.code == EngineContext::ENGINE_CODE
            next false unless error.message.match?(ENGINE_LEXICAL_MARKER)

            name = error.message.match(ENGINE_ELEMENT_NAME)&.[](1)
            next false unless name

            elements = document_elements_named(name)
            next false if elements.empty?

            elements.all? do |element|
              declaration = resolver.resolve(element.name,
                                             element.namespace_uri)
              next false unless declaration
              next false unless name_family_declaration?(declaration,
                                                         resolver)

              scratch = ResultCollector.new(@config)
              begin
                rule.validate(element, declaration, scratch,
                              repository: resolver)
              rescue StandardError
                next false
              end
              scratch.errors.empty?
            end
          end
        end

        # Whether the declaration's simple type is a SINGLE restriction
        # of an XML-name-family builtin carrying only pattern/whitespace
        # facets — the productions this stack implements exactly and the
        # engine's tables lag. Named-base chains and bare builtin
        # references stay engine-trusted: cross-step pattern conjunction
        # is not walked here (SimpleType_w3c/stZ037), and any other
        # facet class (length, enumeration, ranges) leaves the engine's
        # whole-derivation verdict in force (Errata10/errF001).
        #
        # @return [Boolean]
        def name_family_declaration?(declaration, resolver)
          family = %w[
            string normalizedString token Name NCName
            ID IDREF ENTITY IDREFS ENTITIES NMTOKENS
          ].freeze
          type = declaration.simple_type
          if type.nil?
            local = declaration.type.to_s.split(":").last
            type = resolver.resolve_named_type(local) if
              local.to_s.match?(/\S/)
          end
          return false unless type.is_a?(Lutaml::Xml::Schema::Xsd::SimpleType)
          return false if type.list || type.union

          restriction = type.restriction
          return false unless restriction
          return false unless name_family_facets?(restriction)

          family.include?(restriction.base.to_s.split(":").last)
        end

        # @return [Boolean]
        def name_family_facets?(restriction)
          return false unless restriction.is_a?(
            Lutaml::Xml::Schema::Xsd::RestrictionSimpleType,
          )
          return false unless
            restriction.pattern.to_a.any? ||
              restriction.enumeration.to_a.any?

          NAME_FAMILY_EXCLUDED_FACETS.all? do |facet|
            restriction.public_send(facet).to_a.empty?
          end
        end

        # Every element in the document carrying the name, document
        # order (pre-order).
        #
        # @return [Array<XmlElement>]
        def document_elements_named(name)
          root = @document.root_element
          return [] unless root

          found = []
          walk_elements_named(root, name, found)
          found
        end

        # @return [void]
        def walk_elements_named(element, name, found)
          found << element if element.name == name
          Array(element.children).each do |child|
            walk_elements_named(child, name, found) if
              child.is_a?(XmlElement)
          end
        end

        # The element an engine finding's path names — the engine emits
        # bare path segments ("e"), so the lookup descends segment by
        # segment from the root and answers the last segment's first
        # match.
        #
        # @return [XmlElement, nil]
        def document_element_at(location)
          segments = location.to_s.split("/").reject(&:empty?)
          return nil if segments.empty?

          root = @document.root_element
          return nil unless root

          current = root.name == segments.first ? [root] : []
          segments.drop(1).each do |segment|
            current = current.flat_map do |element|
              Array(element.children).select { |child| child.name == segment }
            end
          end
          current.first
        end

        # @return [String, nil] the constraint name a DUPLICATE- or
        #   missing-field-shaped engine message names — other engine
        #   findings sharing the "key 'N':" prefix are not arbitrable
        def engine_constraint_name(message)
          head = message.match(/\A(?:unique|key(?:ref)?)\s+'([^']+)':/i)
          return nil unless head

          shaped = message.match?(/duplicate/i) ||
            message.match?(/missing a field value/i) ||
            message.match?(/does not resolve to any key/i)
          shaped ? head[1] : nil
        end

        # Under a non-1.0 schema dialect the engine's 1.0-only
        # strictness findings arbitrate out — the one-ID-per-element
        # rule is XSD 1.0's (§3.2.6); XSD 1.1 lifted it. The marker is
        # the engine's own wording (leptris-rs#73's 1.0 restoration
        # made it parseable).
        #
        # @return [void]
        def arbitrate_version_findings
          return if @config.schema_version == ValidationConfiguration::DEFAULT_SCHEMA_VERSION

          @result_collector.errors.reject! do |error|
            error.code == EngineContext::ENGINE_CODE &&
              error.message.match?(ONE_ID_PER_ELEMENT_MARKER)
          end
        end

        # Schema-side UPA checking (XSD 1.0 3.8.6). Findings describe the
        # schema rather than the instance, so they surface as warnings.
        #
        # @return [void]
        def run_upa_validation
          @repository.all_schemas.each_value do |schema|
            UniqueParticleAttribution.new(schema).findings.each do |finding|
              @result_collector.add_warning(
                ValidationError.new(
                  code: finding.code,
                  message: finding.message,
                  severity: :warning,
                  context: { schema_path: finding.path },
                ),
              )
            end
          end
        rescue StandardError => e
          @result_collector.add_warning(
            ValidationError.new(
              code: "upa_validation_unavailable",
              message: "UPA validation skipped: #{e.message}",
              severity: :warning,
            ),
          )
        end

        # Run engine-native XSD validation (Moxml::XSD) when the adapter
        # supports it. Findings are additive to rule findings.
        #
        # @return [void]
        def run_engine_validation
          provided = !@provided_engine_context.nil?
          @engine_context = @provided_engine_context ||
            (@engine_context || EngineContext.compile(@repository))
          @rule_registry.all_rules(enabled_only: false).each do |rule|
            rule.engine_context = @engine_context if rule.is_a?(EngineBacked)
          end
          return unless @engine_context&.supported?

          @engine_context.findings_for(@xml_content).each do |finding|
            @result_collector.add_error(finding)
          end
          # One-shot job: free the engine-side schema now — native
          # document pools otherwise accumulate across batched suite runs
          # (moxml#350). A caller-provided context is owned by the
          # caller (Validator/ServeCommand cache across requests).
          @engine_context.release unless provided
        rescue StandardError => e
          @result_collector.add_warning(
            ValidationError.new(
              code: "engine_validation_unavailable",
              message: "Engine validation skipped: #{e.message}",
              severity: :warning,
            ),
          )
        end

        # Parse the XML content into a document object
        #
        # @return [void]
        def parse_xml
          @navigator = XmlNavigator.new(
            @xml_content, base_uri: @document_base_uri
          )
          @document = @navigator.document
          @rule_engine = RuleEngine.new(@rule_registry, @result_collector,
                                        @config&.schema_version)
        rescue Moxml::ParseError => e
          @result_collector.add_error(
            ValidationError.new(
              code: "xml_parse_error",
              message: "Failed to parse XML: #{e.message}",
              severity: :error,
              location: nil,
            ),
          )
        rescue StandardError => e
          @result_collector.add_error(
            ValidationError.new(
              code: "xml_parse_error",
              message: "Unexpected error parsing XML: #{e.message}",
              severity: :error,
              location: nil,
            ),
          )
        end

        # Validate document structure
        #
        # @return [void]
        def validate_structure
          return unless @document && @rule_engine

          @rule_engine.execute_category(:structure, @document, @repository)
        rescue ResultCollector::StopValidationError
          # Stop validation if configured to stop on first error
        end

        # Validate element types
        #
        # @return [void]
        def validate_types
          return unless @document && @rule_engine

          @rule_engine.execute_category(:type, @document, @repository)
        rescue ResultCollector::StopValidationError
          # Stop validation if configured to stop on first error
        end

        # Evaluate document-scoped rules (the Schematron plugin).
        #
        # @return [void]
        def validate_document_rules
          return unless @document && @rule_registry && @result_collector

          @rule_registry.all_rules.each do |rule|
            next unless rule.document_scoped?

            rule.validate_document(@document, @result_collector,
                                   repository: @repository)
          end
        rescue ResultCollector::StopValidationError
          # Respect stop-on-first-error
        rescue StandardError => e
          @result_collector.add_error(
            ValidationError.new(
              code: "rule_execution_error",
              message: "Error executing #{e.class.name}: #{e.message}",
              severity: :error,
            ),
          )
        end

        # Validate constraints
        #
        # @return [void]
        def validate_constraints
          return unless @document && @rule_engine

          @rule_engine.execute_category(:constraint, @document, @repository)
          @rule_engine.execute_category(:facet, @document, @repository)
          @rule_engine.execute_category(:identity, @document, @repository)
        rescue ResultCollector::StopValidationError
          # Stop validation if configured to stop on first error
        end

        # Check if validation should stop early
        #
        # @return [Boolean]
        def should_stop_early?
          @xml_content.nil? || @xml_content.empty?
        end

        # Check if validation should stop after parse
        #
        # @return [Boolean]
        def should_stop_after_parse?
          @config.stop_on_first_error? && @result_collector.has_errors?
        end

        # Check if validation should stop after structure validation
        #
        # @return [Boolean]
        def should_stop_after_structure?
          @config.stop_on_first_error? && @result_collector.has_errors?
        end

        # Check if validation should stop after type validation
        #
        # @return [Boolean]
        def should_stop_after_types?
          @config.stop_on_first_error? && @result_collector.has_errors?
        end

        # Check if validation should stop after constraint validation
        #
        # @return [Boolean]
        def should_stop_after_constraints?
          @config.stop_on_first_error? && @result_collector.has_errors?
        end

        # Build early result for invalid input
        #
        # @return [ValidationResult]
        def early_result
          @result_collector.add_error(
            ValidationError.new(
              code: "invalid_input",
              message: "XML content cannot be nil or empty",
              severity: :error,
              location: nil,
            ),
          )
          result_from_collector
        end

        # Build result from collector
        #
        # @return [ValidationResult]
        def result_from_collector
          @result_collector.to_result
        end
      end
    end
  end
end
