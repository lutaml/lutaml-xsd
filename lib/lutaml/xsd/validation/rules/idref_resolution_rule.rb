# frozen_string_literal: true

require_relative "../validation_rule"
require_relative "../xsd_regex"

module Lutaml
  module Xsd
    module Validation
      module Rules
        # IdrefResolutionRule enforces built-in xs:IDREF(S) resolution
        #
        # XSD 1.0 §3.3.3: every IDREF/IDREFS value must match the value
        # of some ID in the document. Values come from instance
        # attributes, element text typed IDREF(S), AND a declaration's
        # fixed/default supply when the instance omits the attribute —
        # a defaulted IDREFS still references (idZ012: drefs
        # type="xs:IDREFS" default="abc" against a document declaring
        # no ID). IDREFS values tokenize on whitespace; every token
        # must resolve. The scan is two-phase (all IDs first, then all
        # references), so forward references resolve.
        class IdrefResolutionRule < ValidationRule
          include ValueSpace

          def category
            :identity
          end

          def description
            "Validates built-in xs:IDREF(S) values resolve to document IDs"
          end

          def validate(xml_element, schema_element, collector,
                       repository: nil)
            return unless repository
            return unless
              schema_element.is_a?(Lutaml::Xml::Schema::Xsd::Element)

            # The walk invokes the rule per element and per category;
            # the document is scanned exactly once, from the first
            # (root) invocation — element wrappers are not
            # identity-stable across passes.
            return if @scanned

            @scanned = true
            ids = collect_ids(xml_element, repository)
            check_references(xml_element, ids, collector, repository)
          end

          private

          # Phase 1: every ID value in the document (element text and
          # attributes). Mirrors IdUniquenessRule's walk — IDs come
          # from instances only; a declaration cannot supply an ID that
          # the document does not contain.
          #
          # @return [Set<String>]
          def collect_ids(element, repository)
            ids = []
            declaration = repository.resolve(element.name,
                                             element.namespace_uri)
            if declaration
              collect_element_ids(element, declaration, ids, repository)
              collect_attribute_ids(element, declaration, ids, repository)
            end

            element.children.each do |child|
              ids.concat(collect_ids(child, repository))
            end
            ids.compact
          end

          # @return [void]
          def collect_element_ids(element, declaration, ids, repository)
            # ID/IDREF(S) collapse whitespace (token derivation) — the
            # value space is the collapsed form, never the raw lexical
            # (dtZ107447: " John " both sides). Lists of xs:ID assign
            # every item (s3_3_4v15); so does any derived type whose
            # value space includes ID — a restriction of xs:ID, a
            # union containing it, a simpleContent extension over one
            # (s3_3_4v03/v17/v21/v22). An element PRESENT with empty
            # content carries its declaration's default as its value
            # (s3_3_4v11: union_of_ids default="asd" behind the IDREF).
            return unless
              element_content_leaves(declaration, repository).include?("ID")

            text = element.text_content.to_s
            value = if text.strip.empty?
                      # Empty content takes the declaration's supply —
                      # the default when one is declared, else the
                      # fixed value.
                      declaration.default.to_s.match?(/\S/) ? declaration.default : declaration.fixed
                    else
                      text
                    end
            ids.concat(id_tokens(value, declaration, repository))
          end

          # The tokens of a value that actually land in the ID table.
          # A pure-ID type makes every token an ID; a type mixing ID
          # with other leaves (unionOfIDs) classifies each token by the
          # FIRST member whose lexical it matches — a value read as
          # integer or boolean is not an ID (s3_3_4ii15: the idref
          # 'true' does not resolve beside union members
          # integer/boolean/ID). A member's own PATTERN facet decides
          # membership too: a member restricting xs:IDREF with
          # pattern "A.*" claims only A-prefixed tokens, so "B001"
          # there belongs to the next member (id007's mixed lists).
          #
          # @return [Array<String>]
          def id_tokens(value, declaration, repository)
            tokens = xsd_split(value)
            return tokens if tokens.empty?

            spec = element_content_type_spec(declaration)
            guards = repository.builtin_member_guards(spec)
            return tokens if guards.map(&:first).uniq == %w[ID]

            tokens.select { |token| union_token_is_id?(token, guards) }
          end

          # @param guards [Array(Array(String, Array<String>))]
          #   [leaf, patterns] per member, in derivation order
          # @return [Boolean]
          def union_token_is_id?(token, guards)
            guards.any? do |leaf, patterns|
              answer = lexical_answer(leaf, token)
              next false if answer.nil? || !answer
              next false unless member_patterns_accept?(patterns, token)

              return leaf == "ID"
            end
            false
          end

          # Whether every XSD pattern of the member accepts the token.
          #
          # @return [Boolean]
          def member_patterns_accept?(patterns, token)
            patterns.all? do |pattern|
              token.to_s.match?(XsdRegex.to_regexp(pattern))
            end
          end

          # @return [String, SimpleType, nil]
          def element_content_type_spec(declaration)
            return declaration.simple_type if declaration.simple_type
            return declaration.type unless declaration.type.to_s.empty?

            content = declaration.complex_type&.simple_content
            part = content &&
              (Array(content.extension).first ||
               Array(content.restriction).first)
            part&.base
          end

          # @return [void]
          def collect_attribute_ids(element, declaration, ids, repository)
            typed_attributes(declaration, repository, "ID").each do |attr|
              instance = element.attributes.find do |candidate|
                candidate.name == attr.name
              end
              if instance
                ids.concat(id_tokens(instance.value, attr, repository))
              else
                # An absent ID attribute's default supplies the ID
                # (s3_3_4v29: id1 default="abc" behind the IDREFs).
                ids.concat(
                  id_tokens(attr.default || attr.fixed, attr, repository),
                )
              end
            end
          end

          # The builtin leaves the declaration's content type derives
          # from: a direct type reference, an inline simple type, or a
          # simpleContent extension/restriction base.
          #
          # @return [Array<String>]
          def element_content_leaves(declaration, repository)
            repository.builtin_leaf_names(element_content_type_spec(declaration))
          end

          # Phase 2: every IDREF(S) value the document carries or its
          # declarations SUPPLY, each token matched against the IDs.
          #
          # @return [void]
          def check_references(element, ids, collector, repository)
            declaration = repository.resolve(element.name,
                                             element.namespace_uri)
            if declaration
              check_element_reference(element, declaration, ids, collector,
                                      repository)
              check_attribute_references(element, declaration, ids,
                                         collector, repository)
            end

            element.children.each do |child|
              check_references(child, ids, collector, repository)
            end
          end

          # @return [void]
          def check_element_reference(element, declaration, ids, collector,
                                      repository)
            return unless
              builtin_typed?(declaration, repository, "IDREF") ||
                builtin_typed?(declaration, repository, "IDREFS")

            reference_values(element.text_content.to_s).each do |value|
              next if ids.include?(value)

              report_unresolved(value, element, collector, "element")
            end
          end

          # Instance values, then the declaration's fixed/default supply
          # for ABSENT attributes — a defaulted IDREFS still references
          # (idZ012).
          #
          # @return [void]
          def check_attribute_references(element, declaration, ids, collector,
                                         repository)
            typed_attributes(declaration, repository, "IDREF").each do |attr|
              report_tokens(element, attr, ids, collector,
                            instance_value(element, attr))
            end
            typed_attributes(declaration, repository, "IDREFS").each do |attr|
              report_tokens(element, attr, ids, collector,
                            instance_value(element, attr))
            end
          end

          # @return [String, nil]
          def instance_value(element, attr)
            instance = element.attributes.find do |candidate|
              candidate.name == attr.name
            end
            instance&.value || attr.fixed || attr.default
          end

          # @return [void]
          def report_tokens(element, attr, ids, collector, supplied)
            reference_values(supplied).each do |value|
              next if ids.include?(value)

              report_unresolved(value, element, collector,
                                "attribute '#{attr.name}'")
            end
          end

          # IDREF is a single value; IDREFS tokenizes on whitespace.
          # Only tokens in IDREF's own LEXICAL space (NCName) are
          # references — a whitespace-separated value over a
          # list-of-IDREF may carry tokens like '29' or '97' that are
          # not NCNames at all (id006.v01: ids/idrefs contain "23",
          # "12", "29" — the non-NCName tokens are not references
          # and must not report unresolved).
          #
          # @return [Array<String>]
          def reference_values(supplied)
            return [] if supplied.to_s.strip.empty?

            xsd_split(supplied).select { |token| ncname_valid?(token) }
          end

          # @return [void]
          def report_unresolved(value, xml_element, collector, subject)
            report_error(
              collector,
              code: "idref_violation",
              message: "#{subject} has IDREF value '#{value}' that " \
                       "does not match any ID in the document",
              location: xml_element.xpath,
              context: { value: value },
            )
          end

          # Whether the declaration's type derives from the named
          # builtin — through restriction chains, lists, unions and
          # named references (the repository walks the derivation tree;
          # builtin_leaf_names answers for every form).
          #
          # @return [Boolean]
          def builtin_typed?(declaration, repository, name)
            leaves =
              repository.builtin_leaf_names(declaration.simple_type || declaration.type)
            leaves.include?(name)
          end

          # The declaration's own attribute particles typed the builtin:
          # direct attributes, refs resolved to their declarations, and
          # attributeGroup members — along the WHOLE derivation chain,
          # since extension and restriction bodies carry attributes
          # beside the base's (s3_3_4v25: the IDREFs live on the
          # extension, the IDs on its base type).
          #
          # @return [Array<Lutaml::Xml::Schema::Xsd::Attribute>]
          def typed_attributes(schema_element, repository, name)
            type = schema_element.complex_type ||
              repository.resolve_type(schema_element)
            particles = []
            collect_attribute_particles(type, repository, particles, 0)

            particles.filter_map do |particle|
              resolved = particle
              unless particle.ref.to_s.empty?
                resolved = repository.resolve_attribute(
                  particle.ref.split(":").last, nil
                )
              end
              next nil unless resolved && builtin_typed?(resolved, repository,
                                                         name)

              resolved
            end
          end

          # @return [void]
          def collect_attribute_particles(type, repository, particles, depth)
            return if depth > 8
            return unless type.is_a?(Lutaml::Xml::Schema::Xsd::ComplexType)

            particles.concat(Array(type.attribute))
            Array(type.attribute_group).each do |group|
              declaration = repository.resolve_attribute_group(
                (group.ref || group.name).to_s.split(":").last,
              )
              particles.concat(Array(declaration&.attribute))
            end

            content = type.complex_content || type.simple_content
            part = content &&
              (Array(content.extension).first ||
               Array(content.restriction).first)
            return unless part

            particles.concat(Array(part.attribute))
            base = repository.resolve_named_type(
              part.base.to_s.split(":").last,
            )
            collect_attribute_particles(base, repository, particles,
                                        depth + 1)
          end
        end
      end
    end
  end
end
