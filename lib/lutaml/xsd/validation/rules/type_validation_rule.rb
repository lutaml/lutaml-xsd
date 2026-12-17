# frozen_string_literal: true

require_relative "../validation_rule"
require_relative "../xsd_regex"

module Lutaml
  module Xsd
    module Validation
      module Rules
        # TypeValidationRule validates element types
        #
        # This rule checks:
        # - Resolves element type from schema
        # - Validates simple type content
        # - Validates complex type content
        # - Delegates to base type validators and facet validators
        #
        # Based on Jing validator type validation algorithm.
        #
        # @example Using the rule
        #   rule = TypeValidationRule.new
        #   rule.validate(xml_element, schema_element, collector)
        #
        # @see docs/JING_ALGORITHM_PORTING_GUIDE.md Type Validation
        class TypeValidationRule < ValidationRule
          include EngineBacked
          include ValueSpace

          # The ur-simple root: every simple type derives from it
          # (XSD 1.0 §4.1.2).
          ANY_SIMPLE_TYPE_LOCAL = "anySimpleType"

          # The ur-type: root of the type hierarchy, derives from
          # nothing but itself.
          ANY_TYPE_LOCAL = "anyType"

          # Rule category
          #
          # @return [Symbol] :type
          def category
            :type
          end

          # Rule description
          #
          # @return [String]
          def description
            "Validates element content against XSD type definitions"
          end

          # Validate element type
          #
          # Validates the element's content against its type definition,
          # handling both simple and complex types.
          #
          # @param xml_element [XmlElement] The XML element to validate
          # @param schema_element [Lutaml::Xsd::Element] The schema element
          # @param collector [ResultCollector] Collector for validation
          #   results
          # @return [void]
          def validate(xml_element, schema_element, collector,
                       repository: nil)
            return unless schema_element

            return if xsi_nil_handled?(xml_element, schema_element, collector)

            type_def = resolve_element_type(schema_element, repository)
            if XsiType.reference(xml_element)
              type_def = XsiType.resolve(xml_element, repository)
              unless type_def
                # xsi:type may name a built-in — resolve_named_type only sees
                # schema documents (addB028). A builtin override still owes
                # §3.3.4 derivation (stZ056: anyType derives from nothing else).
                return if builtin_override_reference(xml_element) &&
                  builtin_override_handled?(xml_element, schema_element,
                                            collector, repository)

                report_error(
                  collector,
                  code: "xsi_type_unknown",
                  message: "xsi:type '#{xsi_type_name(xml_element)}' does " \
                           "not resolve to a known type definition",
                  location: xml_element.xpath,
                  context: { xsi_type: xsi_type_name(xml_element) },
                )
                return
              end

              declared_local = schema_element.type.to_s.split(":").last.to_s
              if declared_local.match?(/\S/)
                override_local = type_def.name.to_s.split(":").last
                unless override_local == declared_local ||
                    validly_derived?(type_def, declared_local, repository,
                                     0, override_local)
                  report_error(
                    collector,
                    code: "xsi_type_not_derived",
                    message: "xsi:type '#{xsi_type_name(xml_element)}' is " \
                             "not validly derived from the declared type " \
                             "'#{declared_local}'",
                    location: xml_element.xpath,
                    context: { xsi_type: xsi_type_name(xml_element) },
                  )
                  return
                end
              end

              return if abstract_type_used?(type_def, xml_element, collector)

              if override_blocked?(schema_element, type_def, repository)
                report_error(
                  collector,
                  code: "xsi_type_blocked",
                  message: "xsi:type override on element " \
                           "'#{xml_element.name}' is forbidden by its " \
                           "block facet",
                  location: xml_element.xpath,
                  context: { element: xml_element.name },
                )
                return
              end
            elsif schema_element.is_a?(Lutaml::Xml::Schema::Xsd::Element)
              # XSD 1.1 §3.13.3: matching xs:alternative's type replaces declared.
              cta = cta_selected_type(xml_element, schema_element, repository)
              type_def = cta if cta
            end
            if type_def.nil?
              # A type-less declaration is xs:anyType; its fixed value
              # still constrains the lexical content (isDefault070).
              validate_fixed_content(xml_element, schema_element,
                                     xml_element.text_content, collector,
                                     repository: repository)
              return
            end

            case type_def
            when Lutaml::Xsd::SimpleType
              validate_simple_type_content(xml_element, type_def, collector,
                                           repository: repository,
                                           declared: schema_element)
            when Lutaml::Xsd::ComplexType
              return if abstract_type_used?(type_def, xml_element, collector)

              # A fixed value constrains the element as a whole — the
              # complex walk checks the type's model, this checks the
              # declaration's own fixed content (isDefault077).
              validate_fixed_content(xml_element, schema_element,
                                     xml_element.text_content, collector,
                                     repository: repository)
              validate_complex_type_content(xml_element, type_def, collector,
                                            repository: repository,
                                            declared: schema_element)
            else
              # Handle built-in types
              validate_builtin_type(xml_element, type_def, collector,
                                    declared: schema_element,
                                    repository: repository)
            end
          end

          # An abstract complex type can only be used through an
          # xsi:type override naming a DERIVED type — the override
          # itself may not be abstract either (XSD 1.0 §3.4.3).
          #
          # @return [Boolean] true when the error was reported
          def abstract_type_used?(type_def, xml_element, collector)
            return false unless type_def.is_a?(Lutaml::Xsd::ComplexType)
            return false unless type_def.abstract.to_s.match?(/\A(true|1)\z/)

            report_error(
              collector,
              code: "abstract_type_used",
              message: "Type '#{type_def.name}' is abstract and cannot " \
                       "be used as an element's type",
              location: xml_element.xpath,
              context: { element: xml_element.name },
            )
            true
          end

          # XSD 1.0 §3.3.4: an xsi:type override must be validly derived
          # from the declared type — the base chain must reach it. Lists
          # and unions derive from anySimpleType, not from their item or
          # member types, so a pure list/union never qualifies. A union
          # base admits overrides naming a member or validly deriving
          # from one (elemT071); the override's block-kind comes from
          # the member chain (elemT074). Complex types derive through
          # both content kinds — a simpleContent extension of a simple
          # base is a derivation too (elemT058). anySimpleType is the
          # ur-simple root (§4.1.2): EVERY simple type derives from it
          # — restriction-of-builtin chains and pure lists/unions alike
          # (stZ054) — and a simpleContent derivation over a builtin
          # base reaches it transitively (stZ055's extension of
          # xs:string).
          #
          # @return [Boolean]
          def validly_derived?(type, base_local, repository, depth = 0,
                               override_name = nil)
            return false if type.nil? || base_local.to_s.empty? || depth > 10

            if depth.zero?
              base = repository&.resolve_named_type(base_local)
              if base.is_a?(Lutaml::Xml::Schema::Xsd::SimpleType) && base.union
                return union_member_named?(override_name, base) ||
                    union_member_derived?(type, base, repository, depth)
              end
              # A union SUBTYPE (a restriction whose base chain
              # contains a union) admits overrides naming members of
              # the transitive union membership - XSD 1.1 3.13.3
              # (simple012: xsi:type=xs:date over sub-chap, the union
              # subtype with no unions in its transitive membership).
              transitive = transitive_union(base_local, repository, 0)
              if transitive
                return union_member_named?(override_name, transitive) ||
                    union_member_derived?(type, transitive, repository,
                                          depth)
              end
            end

            case type
            when Lutaml::Xml::Schema::Xsd::ComplexType
              part = derivation_part(type)
              return false unless part

              raw_base = part.base.to_s
              next_local = raw_base.split(":").last
              return true if next_local == base_local
              return true if base_local == ANY_SIMPLE_TYPE_LOCAL &&
                builtin_base?(raw_base)

              validly_derived?(
                repository&.resolve_named_type(next_local),
                base_local, repository, depth + 1
              )
            when Lutaml::Xml::Schema::Xsd::SimpleType
              return true if base_local == ANY_SIMPLE_TYPE_LOCAL

              restriction = type.restriction
              return false unless restriction

              next_local = restriction.base.to_s.split(":").last
              return true if next_local == base_local

              validly_derived?(
                repository&.resolve_named_type(next_local),
                base_local, repository, depth + 1
              )
            else
              false
            end
          end

          # The union at the end of a restriction base chain, when the
          # named type is a union SUBTYPE (a restriction of a union).
          #
          # @return [SimpleType, nil]
          def transitive_union(base_local, repository, depth)
            return nil if depth > 6

            base = repository&.resolve_named_type(base_local)
            return nil unless base.is_a?(Lutaml::Xml::Schema::Xsd::SimpleType)

            return base if base.union
            return nil unless base.restriction

            transitive_union(base.restriction.base.to_s.split(":").last,
                             repository, depth + 1)
          end

          # Whether the override names a member of the declared union or

          # validly derives from one (elemT071: R-A restricting member
          # A is a valid override of Union-A; elemT074's rejection comes
          # from its block, not the derivation).
          #
          # @return [Boolean]
          # Whether the override's NAME matches a union member (the
          # builtin members never resolve to definitions - the name
          # comparison is the only face a builtin has).
          #
          # @return [Boolean, nil] nil when the override carries no
          #   name (a resolved definition overrides a member through
          #   the derivation walk instead)
          def union_member_named?(override_name, union_base)
            return false if override_name.to_s.empty?

            union_base.union.member_types.to_s.split(/ +/)
              .map { |m| m.split(":").last }.include?(override_name)
          end

          def union_member_derived?(override, union_base, repository, depth)
            members = union_base.union.member_types.to_s.split(ValueSpace::XSD_WHITESPACE_RUN)
              .map { |m| m.split(":").last }.reject(&:empty?)
            return false if depth > 10

            members.any? do |member_local|
              next true if override.name.to_s.split(":").last == member_local
              next true if validly_derived?(override, member_local, repository,
                                            depth + 1)

              member_type = repository&.resolve_named_type(member_local)
              next false unless member_type.is_a?(
                Lutaml::Xml::Schema::Xsd::SimpleType,
              ) && member_type.union

              union_member_derived?(override, member_type, repository,
                                    depth + 1)
            end
          end

          # Whether a derivation base attribute names a BUILTIN type —
          # the xs:/xsd:-prefixed spellings only. An unresolvable
          # UNPREFIXED base is a lenient-fallback miss, never a builtin
          # (the string-fallback lesson).
          #
          # @param raw_base [String]
          # @return [Boolean]
          def builtin_base?(raw_base)
            prefix = raw_base.to_s.split(":", 2).first
            ValueSpace::BUILTIN_PREFIXES.include?(prefix)
          end

          # XSD 1.0 §3.3.4 / §3.4.6: block on the element declaration
          # AND on the declared complexType forbids replacing the type
          # with one derived by the blocked kind. A type-less
          # declaration's implicit xs:anyType participates too: every
          # simple override restricts it, and a complex override's
          # outermost derivation is its kind (elemT026).
          #
          # @return [Boolean]
          def override_blocked?(schema_element, override_type, repository)
            declared_local = schema_element.type.to_s.split(":").last
            kinds =
              if declared_local.to_s.empty?
                any_type_chain_kinds(override_type, repository)
              else
                direct = derivation_kind_from(override_type, declared_local)
                direct ||= member_derivation_kind(override_type,
                                                  declared_local,
                                                  repository)
                chain = derivation_chain_kinds(override_type, declared_local,
                                               repository)
                (Array(direct) + chain).uniq
              end
            return false if kinds.empty?

            tokens = effective_block_tokens(schema_element, repository)
            declared = repository&.resolve_named_type(declared_local)
            if declared.is_a?(Lutaml::Xml::Schema::Xsd::ComplexType)
              tokens += effective_block_tokens(declared, repository)
            end
            return false if tokens.empty?
            return false unless tokens.include?("#all") ||
              tokens.intersect?(%w[extension restriction])

            blocked = tokens.include?("#all") ? %w[extension restriction] : tokens
            kinds.any? { |kind| blocked.include?(kind) }
          end

          # §3.3.4 clause 2.2.2: the block applies to the derivation
          # IN WHOLE OR IN PART — the kinds of EVERY hop from the
          # override down to the declared type (ctI's indirect shapes).
          #
          # @return [Array<String>]
          def derivation_chain_kinds(type, declared_local, repository,
                                     depth = 0)
            return [] if type.nil? || declared_local.to_s.empty? || depth > 10

            case type
            when Lutaml::Xml::Schema::Xsd::ComplexType
              part = derivation_part(type)
              return [] unless part

              kind = part.class.name.include?("Extension") ? "extension" : "restriction"
              next_local = part.base.to_s.split(":").last
              return [kind] if next_local == declared_local

              [kind, *derivation_chain_kinds(
                repository&.resolve_named_type(next_local), declared_local,
                repository, depth + 1
              )]
            when Lutaml::Xml::Schema::Xsd::SimpleType
              restriction = type.restriction
              return [] unless restriction

              next_local = restriction.base.to_s.split(":").last
              return ["restriction"] if next_local == declared_local

              derivation_chain_kinds(
                repository&.resolve_named_type(next_local), declared_local,
                repository, depth + 1
              )
            end
          end

          # Kinds along the override's whole chain down to the ur-type
          # — a type-less declaration's block governs every hop
          # (particlesIg003: ext extends base, base restricts anyType).
          #
          # @return [Array<String>]
          def any_type_chain_kinds(type, repository, depth = 0)
            return [] if type.nil? || depth > 10

            if type.is_a?(Lutaml::Xml::Schema::Xsd::SimpleType)
              return ["restriction"]
            end

            part = derivation_part(type)
            # A bare complexType (no derivation marker) restricts the
            # ur-type per §3.4.3.
            return ["restriction"] unless part

            kind = part.class.name.include?("Extension") ? "extension" : "restriction"
            next_local = part.base.to_s.split(":").last
            [kind, *any_type_chain_kinds(
              repository&.resolve_named_type(next_local), repository,
              depth + 1
            )]
          end

          # Derivation kind of an override against a type-less
          # declaration's implicit xs:anyType.
          #
          # @return [String, nil]
          def any_type_derivation_kind(override_type)
            case override_type
            when Lutaml::Xml::Schema::Xsd::SimpleType
              "restriction"
            when Lutaml::Xml::Schema::Xsd::ComplexType
              part = derivation_part(override_type)
              return nil unless part

              part.class.name.include?("Extension") ? "extension" : "restriction"
            end
          end

          # Derivation kind of an override that derives from a MEMBER
          # of the declared union — the member chain supplies the kind
          # for block checks (elemT074: R-A restricts member A →
          # "restriction", so block="restriction" forbids the
          # override).
          #
          # @return [String, nil]
          def member_derivation_kind(override_type, declared_local,
                                     repository)
            declared = repository&.resolve_named_type(declared_local)
            return nil unless
              declared.is_a?(Lutaml::Xml::Schema::Xsd::SimpleType) &&
                declared.union

            declared.union.member_types.to_s.split(/\s+/)
              .map { |m| m.split(":").last }.reject(&:empty?)
              .each do |member|
                kind = derivation_kind_from(override_type, member)
                return kind if kind
              end
            nil
          end

          # The derivation kind of the override type when it directly
          # derives from the declared base; nil otherwise.
          #
          private

          # xsi:nil handling: the attribute may appear only on nillable
          # declarations (regardless of its value), and a nilled element
          # must have no content — character or element. Returns true
          # when the element is nilled (nothing further to validate).
          #
          # @return [Boolean]
          def xsi_nil_handled?(xml_element, schema_element, collector)
            nil_attr = xsi_attribute(xml_element, "nil")
            return false unless nil_attr

            nillable = schema_element.nillable.to_s.match?(/\A(true|1)\z/)

            if nil_attr.value.to_s.match?(/\A(true|1)\z/)
              unless nillable
                report_error(
                  collector,
                  code: "xsi_nil_not_allowed",
                  message: "Element '#{xml_element.name}' is not " \
                           "nillable but carries xsi:nil",
                  location: xml_element.xpath,
                  context: { element: xml_element.name },
                )
                return true
              end

              # A fixed value constraint forbids nilled elements
              # outright (addB065; xmllint: "cannot be 'nilled' because
              # there is a fixed value constraint").
              unless schema_element.fixed.to_s.empty?
                report_error(
                  collector,
                  code: "xsi_nil_with_fixed",
                  message: "Element '#{xml_element.name}' cannot be " \
                           "nilled because there is a fixed value " \
                           "constraint defined for it",
                  location: xml_element.xpath,
                  context: { element: xml_element.name },
                )
                return true
              end

              if xml_element.children.empty? &&
                  xml_element.text_content.to_s.empty?
                return true
              end

              report_error(
                collector,
                code: "xsi_nil_with_content",
                message: "Element '#{xml_element.name}' has xsi:nil but " \
                         "carries content",
                location: xml_element.xpath,
                context: { element: xml_element.name },
              )
              return true
            end

            # xsi:nil="false" still advertises nil handling the
            # declaration forbids; content validates normally.
            unless nillable
              report_error(
                collector,
                code: "xsi_nil_not_allowed",
                message: "Element '#{xml_element.name}' is not " \
                         "nillable but carries xsi:nil",
                location: xml_element.xpath,
                context: { element: xml_element.name },
              )
            end
            false
          end

          # The xsi:type attribute value (local part), or nil.
          #
          # @param xml_element [XmlElement]
          # @return [String, nil]
          def xsi_type_name(xml_element)
            XsiType.local_name(xml_element)
          end

          # The xsi:type reference in full (`xsd:boolean`), when it names
          # a built-in type.
          #
          # @param xml_element [XmlElement]
          # @return [String, nil]
          def builtin_override_reference(xml_element)
            XsiType.builtin_reference(xml_element)
          end

          # XSD 1.0 §3.3.4 clause 2.2: a builtin override owes valid
          # derivation from the declared type. anyType derives from
          # nothing but itself; every other builtin derives from
          # anySimpleType (§4.1.2 ancestry table); a named declared
          # type must BE the builtin or one of its ancestors
          # (stZ073b: xs:integer is no derivation of the
          # restriction-of-union st.unionType); a declared UNION admits
          # overrides naming a member or a builtin derived from one
          # (the elemT071 rule, builtin members included).
          #
          # @return [Boolean]
          def builtin_override_undervalued?(xml_element, schema_element,
                                            repository)
            override = xsi_type_name(xml_element).to_s
            declared = declared_local_name(schema_element)
            return false if declared.empty? || declared == override
            return true if override == ANY_TYPE_LOCAL
            return false if declared == ANY_SIMPLE_TYPE_LOCAL

            covered = ValueSpace.builtin_derivation_cover(declared,
                                                          override)
            # The ancestors table answers for BUILTIN declared names
            # only - a named declared type (a union subtype like
            # sub-chap) is not in its domain, and its "false" must not
            # shadow the named-type checks below (simple012).
            return !covered unless covered.nil? ||
              !ValueSpace::BUILTIN_ANCESTORS.key?(declared.to_s)

            declared_type = repository&.resolve_named_type(declared)
            return false unless declared_type.is_a?(
              Lutaml::Xml::Schema::Xsd::SimpleType,
            )

            if declared_type.union
              return !union_member_covers_builtin?(declared_type, override,
                                                   repository)
            end

            # A union SUBTYPE: XSD 1.1 3.13.3 - when the transitive
            # union membership contains no union definitions, the
            # subtype is substitutable by ANY type (simple012/016/050:
            # sub-chap restricting the recursive union dt admits
            # xsi:type=xs:date).
            transitive = transitive_union(declared, repository, 0)
            if transitive
              seen = { transitive => true }.compare_by_identity
              # No unions in the flattened membership: the subtype is
              # substitutable by ANY type - the override stands.
              return false unless membership_has_union?(transitive,
                                                        repository, seen)

              return !union_member_covers_builtin?(transitive, override,
                                                   repository)
            end

            !validly_derived?(declared_type, override, repository)
          end

          # Whether the union's FLATTENED transitive membership
          # contains a union definition (recursive members flatten -
          # dt's own re-entry contributes nothing new).
          #
          # @return [Boolean]
          def membership_has_union?(union_type, repository, seen)
            union_type.union.member_types.to_s.split(/ +/).any? do |member|
              resolved = repository&.resolve_named_type(
                member.to_s.split(":").last,
              )
              next false unless
                resolved.is_a?(Lutaml::Xml::Schema::Xsd::SimpleType)
              next false if seen.key?(resolved)

              if resolved.union
                seen[resolved] = true
                membership_has_union?(resolved, repository, seen) ||
                  true
              else
                false
              end
            end
          end

          # Whether the override builtin is admitted by a declared

          # union: it names a member, or a member's chain reaches it.
          #
          # @return [Boolean]
          def union_member_covers_builtin?(union_type, override, repository)
            members = union_type.union.member_types.to_s.split(/\s+/)
            members.any? do |member|
              local = member.to_s.split(":").last
              next true if local == override

              member_type = repository&.resolve_named_type(local)
              next false unless member_type

              validly_derived?(member_type, override, repository)
            end
          end

          # Handles an element whose xsi:type names a built-in: the
          # §3.3.4 derivation gate, then builtin content validation.
          #
          # @return [Boolean] true when the element was handled
          def builtin_override_handled?(xml_element, schema_element,
                                        collector, repository)
            if builtin_override_undervalued?(xml_element, schema_element,
                                             repository)
              report_error(
                collector,
                code: "xsi_type_not_derived",
                message: "xsi:type '#{xsi_type_name(xml_element)}' is " \
                         "not validly derived from the declared type " \
                         "'#{declared_local_name(schema_element)}'",
                location: xml_element.xpath,
                context: { xsi_type: xsi_type_name(xml_element) },
              )
              return true
            end

            validate_builtin_type(xml_element,
                                  builtin_override_reference(xml_element),
                                  collector,
                                  declared: schema_element,
                                  repository: repository)
            true
          end

          # The declared type's local name ('' when the declaration is
          # type-less — the implicit anyType).
          #
          # @param schema_element [Object]
          # @return [String]
          def declared_local_name(schema_element)
            return "" unless
              schema_element.is_a?(Lutaml::Xml::Schema::Xsd::Element) ||
                schema_element.is_a?(Lutaml::Xml::Schema::Xsd::ComplexType)

            schema_element.type.to_s.split(":").last.to_s
          end

          # Resolve the type definition for an element
          #
          # @param schema_element [Lutaml::Xsd::Element, Lutaml::Xsd::ComplexType] Schema element
          # @return [Lutaml::Xsd::SimpleType, Lutaml::Xsd::ComplexType, nil]
          def resolve_element_type(schema_element, repository = nil,
                                   depth = 0)
            return nil if depth > 8

            # An override-dispatched type IS the type (addB188's
            # assessed root; sun ST_name's simple-type override).
            return schema_element if
              schema_element.is_a?(Lutaml::Xml::Schema::Xsd::ComplexType) ||
                schema_element.is_a?(Lutaml::Xml::Schema::Xsd::SimpleType)

            # Check for inline type definition
            return schema_element.simple_type if
              schema_element.simple_type

            return schema_element.complex_type if
              schema_element.complex_type

            # Check for type reference
            if schema_element.type
              resolved = repository&.resolve_type(schema_element)
              return resolved if resolved

              return schema_element.type
            end

            # An untyped substitution-group member inherits the head's
            # type definition (XSD 1.0 §3.3.2).
            if repository &&
                schema_element.substitution_group.to_s.match?(/\S/)
              head = repository.substitution_head_for(schema_element)
              if head && !head.equal?(schema_element)
                return resolve_element_type(head, repository, depth + 1)
              end
            end

            nil
          end

          # The value a simple-typed element validates against: its text
          # content, or — when the element is empty and the declaration
          # carries a fixed or default value — that supplied value (XSD
          # 1.0 §3.3.3; isDefault005).
          #
          # @param xml_element [XmlElement]
          # @param declared [Lutaml::Xml::Schema::Xsd::Element, nil]
          # @return [String]
          def effective_text(xml_element, declared)
            text = xml_element.text_content.to_s
            return text unless text.strip.empty?
            return text unless declared.is_a?(Lutaml::Xml::Schema::Xsd::Element)

            supplied = [declared.fixed, declared.default].compact.find do |value|
              value.to_s.match?(/\S/)
            end
            supplied.nil? ? text : supplied.to_s
          end

          # XSD 1.0 §3.3.3: a fixed value constrains the element — a
          # non-empty lexical must equal it in the VALUE space
          # (elemQ018). Empty content already validates against the
          # fixed value through effective_text. Union/list-typed
          # declarations map each lexical through the FIRST accepting
          # member (§4.1.7) — 'true' equals fixed '1' as boolean-true
          # (stE050), token collapse equates trailing blanks
          # (stE065/066), float forms compare numerically (stE055).
          #
          # @return [void]
          def validate_fixed_content(xml_element, declared, value, collector,
                                     repository: nil)
            return unless declared.is_a?(Lutaml::Xml::Schema::Xsd::Element)

            fixed = declared.fixed.to_s
            return if fixed.empty?

            if xml_element.children.any?
              report_error(
                collector,
                code: "fixed_content_element_children",
                message: "Element '#{xml_element.name}' has a fixed value " \
                         "and must not have element children",
                location: xml_element.xpath,
                context: { element: xml_element.name, fixed: fixed },
              )
              return
            end
            return if value.to_s.empty?

            # A union's whitespace semantics live on its MEMBERS — the
            # first accepting member supplies the value (§4.1.7), so
            # for union/list declarations the whole-lexical canonical
            # collapse must not shortcut the comparison (stE063: the
            # fixed 'abcd edfgh\n' is not 'abcd edfgh' under
            # normalizedString).
            union_typed = declared.simple_type&.union ||
              declared.simple_type&.list
            unless union_typed
              rule = declared_whitespace_rule(declared)
              return if canonical(value.to_s, rule) == canonical(fixed, rule)
            end
            return if fixed_value_space_equal?(declared, value.to_s,
                                               fixed, repository)

            report_error(
              collector,
              code: "fixed_content_value_mismatch",
              message: "Element '#{xml_element.name}' must have fixed " \
                       "value '#{fixed}'",
              location: xml_element.xpath,
              context: {
                element: xml_element.name,
                expected: fixed,
                actual: value,
              },
            )
          end

          # Value-space equality for union/list-typed declarations:
          # each side keys through the first accepting member and the
          # keys must match.
          #
          # @return [Boolean]
          def fixed_value_space_equal?(declared, value, fixed, repository)
            simple = declared.simple_type
            return false unless simple

            if simple.union
              members = simple.union.member_types.to_s.split(/\s+/)
              return union_keys_equal?(value, fixed, members, repository)
            end
            return false unless simple.list

            item_union = inline_item_union(simple.list, repository)
            return false unless item_union

            left = xsd_split(value)
            right = xsd_split(fixed)
            return false unless left.size == right.size

            left.zip(right).all? do |a, b|
              union_keys_equal?(a, b, item_union, repository)
            end
          end

          # The member_types array of a list's item type: an inline
          # union, else the named union resolved through the
          # repository.
          #
          # @return [Array, nil]
          def inline_item_union(list, repository)
            inline = Array(list.simple_type).first
            return inline.union.member_types.to_s.split(/\s+/) if inline&.union

            reference = list.item_type.to_s.split(":").last
            named = repository&.resolve_named_type(reference)
            return named.union.member_types.to_s.split(/\s+/) if
              named.is_a?(Lutaml::Xml::Schema::Xsd::SimpleType) && named.union

            nil
          end

          # @return [Boolean]
          def union_keys_equal?(value, fixed, members, repository)
            a = first_member_key(value, members, repository)
            b = first_member_key(fixed, members, repository)
            !a.nil? && !b.nil? && a == b
          end

          # @return [Object, nil]
          def first_member_key(lexical, members, repository)
            members.each do |member|
              local = member.to_s.split(":").last
              key = ValueSpace.union_member_value_key(local, lexical)
              return key unless key.nil?

              named = repository&.resolve_named_type(local)
              next unless named.is_a?(Lutaml::Xml::Schema::Xsd::SimpleType)

              if named.union
                nested = first_member_key(lexical,
                                          named.union.member_types.to_s.split(/\s+/),
                                          repository)
                return nested unless nested.nil?
              elsif named.list
                listed = named_list_member_key(named, lexical, repository)
                return listed unless listed.nil?
              end
            end
            nil
          end

          # A named LIST member's value: the ordered sequence of item
          # keys (stE080: union member `list` of xsd:int).
          #
          # @return [Array, nil]
          def named_list_member_key(named, lexical, repository)
            items = xsd_split(lexical)
            item_local = named.list.item_type.to_s.split(":").last
            keys = items.map do |item|
              key = ValueSpace.union_member_value_key(item_local, item)
              next key unless key.nil?

              nested_named = repository&.resolve_named_type(item_local)
              next nil unless nested_named.is_a?(
                Lutaml::Xml::Schema::Xsd::SimpleType,
              )
              next nil unless nested_named.union

              first_member_key(item,
                               nested_named.union.member_types.to_s.split(/\s+/),
                               repository)
            end
            keys.any?(&:nil?) ? nil : keys
          end

          # @return [Symbol] :preserve, :replace or :collapse
          def declared_whitespace_rule(declared)
            reference = declared.type.to_s
            local =
              if reference.match?(/\S/)
                return :preserve unless
                  %w[xs xsd].include?(reference.split(":").first)

                reference.split(":").last
              elsif declared.simple_type&.restriction
                declared.simple_type.restriction.base.to_s.split(":").last
              end

            case local
            when "string", "anySimpleType"
              # anySimpleType's whiteSpace is PRESERVE (the ur-simple
              # type canonicalizes nothing) — a fixed compare against
              # it compares the raw lexical (test93160).
              :preserve
            when "normalizedString"
              :replace
            else
              :collapse
            end
          end

          # @return [String]
          def canonical(value, rule)
            case rule
            when :collapse
              xsd_collapse(value)
            when :replace
              value.to_s.gsub(/[\t\n\r]/, " ")
            else
              value.to_s
            end
          end

          # Validate simple type content
          #
          # @param xml_element [XmlElement] The XML element
          # @param simple_type [Lutaml::Xsd::SimpleType] The simple type def
          # @param collector [ResultCollector] Result collector
          # @return [void]
          def validate_simple_type_content(xml_element, simple_type,
                                           collector, repository: nil,
                                           declared: nil)
            value = effective_text(xml_element, declared)
            validate_fixed_content(xml_element, declared, value, collector,
                                   repository: repository)

            # Validate base type if present
            if simple_type.restriction
              validate_restriction(value, simple_type.restriction,
                                   xml_element, collector,
                                   repository: repository)
            elsif simple_type.list
              validate_list(value, simple_type.list, xml_element, collector,
                            repository: repository)
            elsif simple_type.union
              validate_union(value, simple_type.union, xml_element, collector,
                             repository: repository)
            end
          end

          # Validate complex type content
          #
          # @param xml_element [XmlElement] The XML element
          # @param complex_type [Lutaml::Xsd::ComplexType] Complex type def
          # @param collector [ResultCollector] Result collector
          # @return [void]
          def validate_complex_type_content(xml_element, complex_type,
                                            collector, repository: nil,
                                            declared: nil)
            # Complex type validation is handled by:
            # - AttributeValidationRule for attributes
            # - ContentModelValidationRule for content model
            # This rule focuses on type-level constraints

            # Check for simple content
            if complex_type.simple_content
              validate_simple_content(xml_element, complex_type.simple_content,
                                      collector, repository: repository,
                                                 declared: declared)
            end
          end

          # Validate restriction facets
          #
          # @param value [String] The value to validate
          # @param restriction [Lutaml::Xsd::RestrictionSimpleType] Restriction
          # @param xml_element [XmlElement] The XML element
          # @param collector [ResultCollector] Result collector
          # @return [void]
          def validate_restriction(value, restriction, xml_element, collector,
                                   repository: nil, skip_base: false)
            # Validate base type first
            if restriction.base && !skip_base
              validate_base_type(value, restriction.base, xml_element,
                                 collector)
            end

            # List-derived types: XSD Part 2 §4.3.4/4.3.5 — pattern,
            # enumeration, and length facets on a restriction of a list
            # apply to the whitespace-collapsed list lexical as a whole
            # (d2_4_1_2v01: pattern '123 (\d+\s)*456'; stG010: collapsed
            # 'CA' matches enumeration 'CA').
            if repository &&
                list_derived?(restriction.base.to_s.split(":").last,
                              repository)
              validate_facets(xsd_collapse(value), restriction, xml_element,
                              collector, repository: repository)
              return
            end

            # Validate facets
            validate_facets(value, restriction, xml_element, collector,
                            repository: repository)
          end

          # Validate base type
          #
          # @param value [String] The value to validate
          # @param base_type [String] The base type name
          # @param xml_element [XmlElement] The XML element
          # @param collector [ResultCollector] Result collector
          # @return [void]
          def validate_base_type(value, base_type, xml_element, collector)
            answer = engine_builtin_answer(base_type, value)
            return if answer.nil? || answer

            report_error(
              collector,
              code: "type_validation_error",
              message: "'#{value}' is not a valid #{base_type}",
              location: xml_element.xpath,
              context: { value: value, type: base_type },
            )
          end

          # Validate facets
          #
          # @param value [String] The value to validate
          # @param restriction [Lutaml::Xsd::RestrictionSimpleType] Restriction
          # @param xml_element [XmlElement] The XML element
          # @param collector [ResultCollector] Result collector
          # @return [void]
          def validate_facets(value, restriction, xml_element, collector,
                              repository: nil)
            # Check each facet type
            validate_pattern_facets(value, restriction, xml_element, collector)
            validate_length_facets(value, restriction, xml_element, collector,
                                   repository: repository)
            validate_range_facets(value, restriction, xml_element, collector)
            validate_enumeration_facets(value, restriction, xml_element,
                                        collector)
            validate_digits_facets(value, restriction, xml_element, collector)
          end

          # Digit-family facets on decimal lexicals: totalDigits bounds
          # the normalized significant digits, fractionDigits the scale
          # (ii01a: -899.990e2 normalizes to 89999.0 — 6 digits past
          # totalDigits=5; ii01b: -63e-4 normalizes to 0.0063 — scale 4
          # past maxScale=3).
          #
          # @return [void]
          def validate_digits_facets(value, restriction, xml_element,
                                     collector)
            layout = decimal_digit_layout(value)
            return unless layout

            total, frac = layout
            total_limit = Array(restriction.total_digits).first
            if total_limit && total > total_limit.value.to_i
              report_error(
                collector,
                code: "total_digits_violation",
                message: "Value '#{value}' has #{total} digits, " \
                         "violating totalDigits='#{total_limit.value}'",
                location: xml_element.xpath,
                context: { value: value, facet: "totalDigits",
                           bound: total_limit.value },
              )
            end
            frac_limit = Array(restriction.fraction_digits).first
            if frac_limit && frac > frac_limit.value.to_i
              report_error(
                collector,
                code: "fraction_digits_violation",
                message: "Value '#{value}' has #{frac} fractional " \
                         "digits, violating " \
                         "fractionDigits='#{frac_limit.value}'",
                location: xml_element.xpath,
                context: { value: value, facet: "fractionDigits",
                           bound: frac_limit.value },
              )
            end
            validate_scale_facets(value, restriction, xml_element, collector)
          end

          # XSD 1.1 §4.3.17/4.3.18: minScale and maxScale bound the
          # scale (fractional digits minus exponent) of a
          # precisionDecimal lexical (d3_3_4ii01bi).
          #
          # @return [void]
          def validate_scale_facets(value, restriction, xml_element, collector)
            return unless restriction.is_a?(
              Lutaml::Xml::Schema::Xsd::RestrictionSimpleType,
            )

            scale = precision_decimal_scale(value)
            return unless scale

            min_limit = Array(restriction.min_scale).first
            if min_limit && scale < min_limit.value.to_i
              report_error(
                collector,
                code: "min_scale_violation",
                message: "Value '#{value}' has scale #{scale}, violating " \
                         "minScale='#{min_limit.value}'",
                location: xml_element.xpath,
                context: { value: value, facet: "minScale",
                           bound: min_limit.value },
              )
            end
            max_limit = Array(restriction.max_scale).first
            return unless max_limit && scale > max_limit.value.to_i

            report_error(
              collector,
              code: "max_scale_violation",
              message: "Value '#{value}' has scale #{scale}, violating " \
                       "maxScale='#{max_limit.value}'",
              location: xml_element.xpath,
              context: { value: value, facet: "maxScale",
                         bound: max_limit.value },
            )
          end

          # Validate pattern facets
          #
          # @param value [String] The value
          # @param restriction [Lutaml::Xsd::RestrictionSimpleType] Restriction
          # @param xml_element [XmlElement] The element
          # @param collector [ResultCollector] Result collector
          # @return [void]
          def validate_pattern_facets(value, restriction, xml_element,
                                      collector)
            return unless restriction.pattern

            patterns = Array(restriction.pattern)
            return if patterns.empty?

            # Multiple pattern facets on ONE restriction step are
            # alternatives (XSD Part 2 §4.3.4.4): valid when the value
            # matches any of them (p16). Steps in a derivation chain
            # each get their own call and remain conjunctive.
            candidates = patterns.filter_map do |pattern|
              pattern_value = pattern.value || pattern.to_s
              begin
                [pattern_value, XsdRegex.to_regexp(pattern_value)]
              rescue RegexpError => e
                report_warning(
                  collector,
                  code: "invalid_pattern",
                  message: "Invalid pattern in schema: #{e.message}",
                  location: xml_element.xpath,
                )
                nil
              end
            end
            return if candidates.empty?

            # The whiteSpace facet normalizes the VALUE SPACE before
            # pattern matching (simple085: the collapse-declared union
            # member turns "  Hello           world" into "Hello
            # world" — the pattern compares the normalized value).
            normalized = facet_value(value, restriction)
            return if candidates.any? { |(_, regex)| normalized.match?(regex) }

            unmatched = candidates.map(&:first).join(" | ")
            report_error(
              collector,
              code: "pattern_mismatch",
              message: "Value '#{value}' does not match pattern " \
                       "'#{unmatched}'",
              location: xml_element.xpath,
              context: {
                value: value,
                pattern: unmatched,
              },
            )
          end

          # Validate length facets
          #
          # @param value [String] The value
          # @param restriction [Lutaml::Xsd::RestrictionSimpleType] Restriction
          # @param xml_element [XmlElement] The element
          # @param collector [ResultCollector] Result collector
          # @return [void]
          # The value the length facets measure: whitespace-normalized
          # per the restriction's effective whiteSpace — an explicit
          # facet wins, then the builtin base's default; preserve keeps
          # every character (ctD028: "len\t\t" is five characters).
          #
          # @return [String]
          def facet_value(value, restriction)
            case whitespace_mode_for_facets(restriction)
            when :collapse
              xsd_collapse(value)
            when :replace
              value.to_s.gsub(/[\t\n\r]/, " ")
            else
              value.to_s
            end
          end

          # @return [Symbol] :preserve, :replace or :collapse
          def whitespace_mode_for_facets(restriction)
            explicit = Array(restriction.white_space).first&.value.to_s
            return explicit.to_sym unless explicit.empty?

            case restriction.base.to_s.split(":").last
            when "string"
              :preserve
            when "normalizedString"
              :replace
            else
              :collapse
            end
          end

          def validate_length_facets(value, restriction, xml_element,
                                     collector, repository: nil)
            # Length facets measure characters/octets/items; QName and
            # NOTATION value spaces are (uri, name) tuples and name
            # references — the suite exempts them from length semantics
            # (QName/NOTATION length families).
            base_local = restriction.base.to_s.split(":").last
            return if %w[QName NOTATION].include?(base_local)

            value_length = measured_length(
              facet_value(value, restriction), restriction,
              repository: repository, base_local: base_local
            )

            # Facet collections are arrays; an empty array must not be
            # treated as a present facet.
            length_facet = Array(restriction.length).first
            if length_facet
              expected_length = length_facet.value.to_i
              if value_length != expected_length
                report_error(
                  collector,
                  code: "length_mismatch",
                  message: "Value length #{value_length} does not equal " \
                           "required length #{expected_length}",
                  location: xml_element.xpath,
                  context: {
                    value: value,
                    expected_length: expected_length,
                    actual_length: value_length,
                  },
                )
              end
            end

            # Check minimum length
            min_length_facet = Array(restriction.min_length).first
            if min_length_facet
              min_length = min_length_facet.value.to_i
              if value_length < min_length
                report_error(
                  collector,
                  code: "min_length_violation",
                  message: "Value length #{value_length} is less than " \
                           "minimum #{min_length}",
                  location: xml_element.xpath,
                  context: {
                    value: value,
                    min_length: min_length,
                    actual_length: value_length,
                  },
                )
              end
            end

            # Check maximum length
            max_length_facet = Array(restriction.max_length).first
            return unless max_length_facet

            max_length = max_length_facet.value.to_i
            return unless value_length > max_length

            report_error(
              collector,
              code: "max_length_violation",
              message: "Value length #{value_length} exceeds maximum " \
                       "#{max_length}",
              location: xml_element.xpath,
              context: {
                value: value,
                max_length: max_length,
                actual_length: value_length,
              },
            )
          end

          # Validate range facets
          #
          # @param value [String] The value
          # @param restriction [Lutaml::Xsd::RestrictionSimpleType] Restriction
          # @param xml_element [XmlElement] The element
          # @param collector [ResultCollector] Result collector
          # @return [void]
          def validate_range_facets(value, restriction, xml_element, collector)
            domain = range_domain(restriction.base)
            RANGE_FACETS.each do |facet, compare|
              facet_values = Array(restriction.public_send(facet))
              next if facet_values.empty?

              bound = facet_values.first.value
              value_key = facet_key(value, domain)
              bound_key = facet_key(bound, domain)
              next unless value_key && bound_key
              next if compare.call(value_key, bound_key)

              report_error(
                collector,
                code: "#{facet}_violation",
                message: "Value '#{value}' violates #{facet}='#{bound}'",
                location: xml_element.xpath,
                context: { value: value, bound: bound, facet: facet },
              )
            end
          end

          # Compares the value and bound as integers, then floats; facets
          # on non-numeric types (dates, strings) are not checked here.
          # Validate enumeration facets
          #
          # @param value [String] The value
          # @param restriction [Lutaml::Xsd::RestrictionSimpleType] Restriction
          # @param xml_element [XmlElement] The element
          # @param collector [ResultCollector] Result collector
          # @return [void]
          def validate_enumeration_facets(value, restriction, xml_element,
                                          collector)
            return unless restriction.enumeration

            enumerations = Array(restriction.enumeration)
            return if enumerations.empty?

            allowed_values = enumerations.map do |enum|
              enum.value || enum.to_s
            end

            normalized = facet_value(value, restriction)
            return if allowed_values.include?(value) ||
              allowed_values.include?(normalized)
            # Appendix E membership is by VALUE: timezone-shifted
            # lexical forms of the same instant are members (the #27
            # reading — "+00:00" equals "Z").
            return if temporal_enumeration_match?(allowed_values, value,
                                                  restriction.base)
            # Numeric membership is by VALUE too: 9.9900e0 ≡ 9.99 in
            # the double space (simple022).
            return if numeric_enumeration_match?(allowed_values, value,
                                                 restriction.base)

            report_error(
              collector,
              code: "enumeration_violation",
              message: "Value '#{value}' is not in enumeration",
              location: xml_element.xpath,
              context: {
                value: value,
                allowed_values: allowed_values,
              },
              suggestion: "Use one of: #{allowed_values.join(', ')}",
            )
          end

          # Value-space membership for numeric enumerations: the value
          # and any allowed lexical compare by their canonical numeric
          # keys (9.9900e0 ≡ 9.99 in the double space — simple022).
          # Non-numeric lexicals never match; the string compare stays
          # authoritative.
          #
          # @return [Boolean]
          def numeric_enumeration_match?(allowed_values, value, base)
            domain = range_domain(base)
            return false if domain == :temporal

            value_key = facet_key(value, domain)
            return false if value_key.nil?

            allowed_values.any? do |allowed|
              key = facet_key(allowed, domain)
              !key.nil? && key == value_key
            end
          end

          # Calendar-key membership for temporal enumerations: both
          # sides compare by their temporal facet keys, so timezone
          # shifts (0000-06+00:00 = 0000-06Z) and the year-zero sign
          # (-0000-02 = 0000-02) denote the same value. Keyless forms
          # never match — the string compare stays authoritative.
          #
          # @return [Boolean]
          def temporal_enumeration_match?(allowed_values, value, base)
            return false unless range_domain(base) == :temporal

            key = facet_key(value, :temporal)
            return false if key.nil?

            allowed_values.any? do |allowed|
              allowed_key = facet_key(allowed, :temporal)
              !allowed_key.nil? && allowed_key == key
            end
          end

          # Validate list type
          #
          # @param value [String] The value
          # @param list [Lutaml::Xsd::List] The list definition
          # @param xml_element [XmlElement] The element
          # @param collector [ResultCollector] Result collector
          # @return [void]
          def validate_list(value, list, xml_element, collector,
                            repository: nil)
            items = value.split(/\s+/).reject(&:empty?)
            return if items.empty?

            inline = Array(list.simple_type).first
            if inline.is_a?(Lutaml::Xml::Schema::Xsd::SimpleType) &&
                inline.restriction
              items.each do |item|
                validate_facets(item, inline.restriction, xml_element,
                                collector)
              end
              return
            end

            local = list.item_type.to_s.split(":").last
            return if local.to_s.empty?

            named = repository&.resolve_named_type(local)
            if named.is_a?(Lutaml::Xsd::SimpleType) && named.restriction
              items.each do |item|
                validate_facets(item, named.restriction, xml_element,
                                collector)
              end
              return
            end
            if named.nil? && !ValueSpace::BUILTIN_ANCESTORS.key?(local) &&
                !builtin_base?(list.item_type.to_s)
              report_error(
                collector,
                code: "unresolved_item_type",
                message: "List itemType '#{list.item_type}' does not " \
                         "resolve to a known simple type",
                location: xml_element.xpath,
                context: { item_type: list.item_type.to_s },
              )
              return
            end

            items.each do |item|
              answer = engine_builtin_answer(local, item)
              next if answer.nil? || answer

              report_error(
                collector,
                code: "list_item_violation",
                message: "List item '#{item}' is not a valid #{local}",
                location: xml_element.xpath,
                context: { item: item, item_type: local },
              )
            end
          end

          # Validate union type
          #
          # @param value [String] The value
          # @param union [Lutaml::Xsd::Union] The union definition
          # @param xml_element [XmlElement] The element
          # @param collector [ResultCollector] Result collector
          # @return [void]
          def validate_union(value, union, xml_element, collector,
                             repository: nil)
            return if union_accepts?(value, union, xml_element, collector,
                                     repository)

            report_error(
              collector,
              code: "union_violation",
              message: "Value '#{value}' does not match any member type " \
                       "of the union",
              location: xml_element.xpath,
              context: { value: value },
            )
          end

          # A value is valid when any member of the union accepts it.
          # Members are inline simple types or whitespace-separated
          # type references; dry runs collect into a throwaway collector.
          def union_accepts?(value, union, xml_element, _collector,
                             repository)
            Array(union.simple_type).each do |member|
              dry = ResultCollector.new(ValidationConfiguration.new)
              if member.restriction
                # List-derived member bases are whitespace-collapsed:
                # the raw element text keeps its indentation (stH005).
                member_value = value
                if repository &&
                    list_derived?(
                      member.restriction.base.to_s.split(":").last,
                      repository,
                    )
                  member_value = xsd_collapse(value)
                end
                # The inline restriction's own facets never re-check the
                # base lexical: gate on it first — a member whose base
                # rejects only excludes ITSELF (idK015: 'small' fails
                # the positiveInteger member but matches the NMTOKEN
                # member; d3_4_26ii06 — --P45Y23M is not a
                # yearMonthDuration lexical).
                base = member.restriction.base.to_s
                next if base.match?(/\S/) &&
                  engine_builtin_answer(base, member_value) == false

                validate_facets(member_value, member.restriction,
                                xml_element, dry)
                return true if dry.errors.empty? && dry.warnings.empty?
              else
                return true
              end
            end

            union.member_types.to_s.split(/\s+/).any? do |ref|
              ref_accepts?(value, ref, xml_element, repository)
            end
          end

          def ref_accepts?(value, ref, xml_element, repository)
            local = ref.to_s.split(":").last
            return false if local.to_s.empty?

            answer = engine_builtin_answer(local, value)
            return answer if [true, false].include?(answer)

            named = repository&.resolve_named_type(local)
            return false unless named.is_a?(Lutaml::Xsd::SimpleType)

            dry = ResultCollector.new(ValidationConfiguration.new)
            if named.restriction
              validate_facets(value, named.restriction, xml_element, dry)
              dry.errors.empty? && dry.warnings.empty?
            else
              true
            end
          end

          # Validate simple content
          #
          # @param xml_element [XmlElement] The element
          # @param simple_content [Lutaml::Xsd::SimpleContent] Simple content
          # @param collector [ResultCollector] Result collector
          # @return [void]
          def validate_simple_content(xml_element, simple_content, collector,
                                      repository: nil, declared: nil,
                                      depth: 0)
            return if depth > 10

            # Simple content means element has text content and attributes
            # Validate the text content as a simple type
            if simple_content.extension
              validate_simple_content_base(
                xml_element, simple_content.extension.base, collector,
                repository: repository, declared: declared, depth: depth
              )
            elsif simple_content.restriction
              # Restriction constrains a simple type
              value = xml_element.text_content
              validate_restriction(value, simple_content.restriction,
                                   xml_element, collector,
                                   repository: repository, skip_base: true)
              validate_simple_content_base(
                xml_element, simple_content.restriction.base, collector,
                repository: repository, declared: declared, depth: depth
              )
            end
          end

          # Validate the simple type behind a simpleContent base
          # reference: builtin lexical space, named simple type, or a
          # complex type's own simpleContent chain (simpleContent
          # restriction/extension may derive from another complex type).
          #
          # @return [void]
          def validate_simple_content_base(xml_element, reference, collector,
                                           repository:, declared:, depth:)
            raw_base = reference.to_s
            return if raw_base.empty?

            if builtin_base?(raw_base)
              validate_builtin_type(xml_element, raw_base, collector,
                                    declared: declared,
                                    repository: repository)
              return
            end

            base_type = repository&.resolve_named_type(
              raw_base.split(":").last,
            )
            case base_type
            when Lutaml::Xml::Schema::Xsd::SimpleType
              validate_simple_type_content(xml_element, base_type, collector,
                                           repository: repository,
                                           declared: declared)
            when Lutaml::Xml::Schema::Xsd::ComplexType
              if base_type.simple_content
                validate_simple_content(xml_element, base_type.simple_content,
                                        collector, repository: repository,
                                                   declared: declared,
                                                   depth: depth + 1)
              end
            end
          end

          # Validate built-in type
          #
          # The engine answers builtin lexical checks when the adapter ships
          # an XSD engine; otherwise validation stays unimplemented here
          # (matching historical behavior).
          #
          # @param xml_element [XmlElement] The element
          # @param type_name [String] The type name
          # @param collector [ResultCollector] Result collector
          # @return [void]
          def validate_builtin_type(xml_element, type_name, collector,
                                    declared: nil, repository: nil)
            value = effective_text(xml_element, declared)
            validate_fixed_content(xml_element, declared, value, collector,
                                   repository: repository)
            # A simple type has no element content: children under a
            # builtin-typed element are illegal even when the lexical
            # text is fine (dtZ86723 — the xsi:type-overridden root
            # carries a stray child beside a valid int). xs:anyType
            # overrides admit anything (isDefault072); unresolvable
            # type REFERENCES arrive here as bare names (the lenient
            # fallback returns schema_element.type) and are not
            # builtin-typed at all (idF/idG's redefine-lenient
            # "tabletype").
            prefix = type_name.to_s.split(":").first
            local = type_name.to_s.split(":").last
            if BUILTIN_PREFIXES.include?(prefix) && local == "NOTATION"
              report_error(
                collector,
                code: "abstract_notation_type",
                message: "Element '#{xml_element.name}' uses #{type_name} " \
                         "directly; only a derived subtype with enumeration " \
                         "facets is valid",
                location: xml_element.xpath,
                context: { element: xml_element.name, type: type_name },
              )
              return
            end
            if !xml_element.children.empty? &&
                BUILTIN_PREFIXES.include?(prefix) &&
                local != "anyType"
              report_error(
                collector,
                code: "simple_type_element_content",
                message: "Element '#{xml_element.name}' has a simple " \
                         "type (#{type_name}) and cannot carry " \
                         "element children",
                location: xml_element.xpath,
                context: {
                  element: xml_element.name,
                  type: type_name,
                },
              )
            end
            answer = engine_builtin_answer(type_name, value)
            return if answer.nil?
            return if answer

            report_error(
              collector,
              code: "type_validation_error",
              message: "'#{value}' is not a valid " \
                       "#{type_name}",
              location: xml_element.xpath,
              context: {
                value: value,
                type: type_name,
              },
            )
          end

          # Engine answer for a builtin lexical check, nil when unavailable
          #
          # @param type_name [String] XSD type name (any prefix spelling)
          # @param value [String, nil] The lexical value
          # @return [Boolean, nil]
          def engine_builtin_answer(type_name, value)
            own = lexical_answer(type_name, value)
            return own unless own.nil?

            engine = validation_engine
            return unless engine&.supported?

            engine.builtin_valid?(
              "xs:#{type_name.to_s.split(':').last}", value
            )
          end
        end
      end
    end
  end
end
