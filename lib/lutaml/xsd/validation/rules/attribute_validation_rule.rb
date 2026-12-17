# frozen_string_literal: true

require_relative "../validation_rule"
require_relative "../xsd_regex"

module Lutaml
  module Xsd
    module Validation
      module Rules
        # AttributeValidationRule validates element attributes
        #
        # This rule checks:
        # - Required attributes are present
        # - Attribute values match schema definitions
        # - No unexpected attributes exist
        # - Attribute types are valid
        #
        # Based on Jing validator attribute validation algorithm.
        #
        # @example Using the rule
        #   rule = AttributeValidationRule.new
        #   rule.validate(xml_element, schema_element, collector)
        #
        # @see docs/JING_ALGORITHM_PORTING_GUIDE.md Attribute Validation
        class AttributeValidationRule < ValidationRule
          include EngineBacked
          include ValueSpace

          # The schema version the job validates against — the 1.1
          # wildcard semantics (notQName/notNamespace, the extension
          # union) key off it. Injected by ValidationJob.
          attr_writer :schema_version

          def schema_version
            @schema_version ||
              ValidationConfiguration::DEFAULT_SCHEMA_VERSION
          end

          PROBE_SCHEMA = <<~XSD
            <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
              <xs:complexType name="probe">
                <xs:anyAttribute namespace="##local"/>
              </xs:complexType>
            </xs:schema>
          XSD

          CONTENT_KINDS = %i[complex_content simple_content].freeze
          CONTENT_PART_KINDS = %i[extension restriction].freeze

          # length/minLength/maxLength are forbidden on QName and
          # NOTATION and every type derived from them (XSD 1.0
          # §4.3.1.2): a restriction carrying them is ignored there.
          FORBIDDEN_LENGTH_BASES = %w[QName NOTATION].freeze
          FORBIDDEN_LENGTH_DEPTH_LIMIT = 8

          # Rule category
          #
          # @return [Symbol] :constraint
          def category
            :constraint
          end

          # Rule description
          #
          # @return [String]
          def description
            "Validates element attributes against schema definitions"
          end

          # Validate element attributes
          #
          # Validates all attributes of an XML element against the schema
          # definition, checking presence of required attributes, validity
          # of values, and absence of unexpected attributes.
          #
          # @param xml_element [XmlElement] The XML element to validate
          # @param schema_element [Lutaml::Xsd::Element, Lutaml::Xsd::ComplexType]
          #   The schema definition
          # @param collector [ResultCollector] Collector for validation results
          # @return [void]
          def validate(xml_element, schema_element, collector,
                       repository: nil)
            return unless schema_element

            # An element whose type is xs:anyType — declared, defaulted
            # (no type at all), or overridden — accepts any attributes.
            return if any_type_attributes?(xml_element, schema_element)

            schema_attributes =
              collect_schema_attributes(schema_element, repository,
                                        xml_element)
            # Ref attributes resolve to the global declaration they
            # reference — the particle carries no name of its own.
            # The raw list stays for the required check (use lives on
            # the particle, not the declaration).
            resolved_attributes =
              resolve_schema_attributes(schema_attributes, repository)
            xml_attributes = xml_element.attributes
            wildcards = collect_any_attribute(schema_element, repository,
                                              xml_element)

            # Step 1: Check required attributes are present
            validate_required_attributes(xml_element, schema_attributes,
                                         resolved_attributes,
                                         xml_attributes, collector)

            # Step 1b: Check prohibited attributes are absent — the
            # declaration exists, its USE does not (attF001). Three
            # suite-arbitrated exemptions: a wildcard that admits the
            # attribute shadows the prohibition (attZ002); fixed plus
            # prohibited is an illegal declaration combo and the suite
            # treats the whole declaration as inert (attP031); and a
            # prohibition arriving through DERIVATION is refinement
            # incoherence the suite ignores (attZ007v, attZ015).
            validate_prohibited_attributes(xml_element, schema_attributes,
                                           xml_attributes, collector,
                                           wildcards: wildcards)

            # Step 2: Validate attribute values
            validate_attribute_values(xml_element, resolved_attributes,
                                      xml_attributes, collector,
                                      repository: repository,
                                      schema_element: schema_element,
                                      raw_attrs: schema_attributes)

            # Step 3: Check for unexpected attributes
            validate_no_unexpected_attributes(xml_element,
                                              resolved_attributes,
                                              xml_attributes, collector,
                                              wildcards: wildcards,
                                              repository: repository,
                                              schema_element: schema_element)
          end

          # The Ruby wildcard decision for one attribute — the public
          # arbitration surface the engine-finding reconciliation
          # consults (the native engine's wildcard verdicts lag the
          # Ruby semantics, wild083's union among them).
          #
          # @param xml_element [XmlElement]
          # @param xml_attr [XmlAttribute]
          # @param repository [SchemaDefinitionResolver]
          # @return [Boolean]
          def attribute_wildcard_admitted?(xml_element, xml_attr, repository)
            declaration = repository.resolve(xml_element.name,
                                             xml_element.namespace_uri)
            wildcards = collect_any_attribute(declaration, repository,
                                              xml_element)
            wildcard_admission(xml_attr, xml_element, wildcards,
                               repository).first
          end

          private

          # @return [Array<Lutaml::Xml::Schema::Xsd::Attribute>] the
          #   declarations ref particles point at (unresolvable refs and
          #   direct declarations pass through).
          def resolve_schema_attributes(schema_attrs, repository)
            schema_attrs.map do |attr|
              ref = attr.ref.to_s
              next attr if ref.empty?

              parts = ref.split(":")
              local = parts.last
              declaration =
                if parts.size == 2 && parts.first == "xml"
                  # xml:base and friends are declared by the spec itself;
                  # a NON-builtin xml: reference (addB187's xml:blah)
                  # resolves through the imported xml-namespace schema —
                  # whose documents carry no target namespace, so the
                  # declaration lives under no namespace.
                  XmlBuiltins.attribute(local) ||
                    repository&.resolve_attribute(local,
                                                  XmlBuiltins::NAMESPACE) ||
                    repository&.resolve_attribute(local, nil)
                else
                  repository&.resolve_attribute(local, nil)
                end
              declaration || attr
            end
          end

          # Whether the element's effective type is xs:anyType: the
          # declared reference names it, the element declares no type at
          # all (implicit anyType, XSD 1.0 §3.3.2), or xsi:type
          # overrides to it (isDefault072).
          #
          # @return [Boolean]
          def any_type_attributes?(xml_element, schema_element)
            return false unless
              schema_element.is_a?(Lutaml::Xml::Schema::Xsd::Element)

            xsi = XsiType.reference(xml_element)
            if xsi
              return XsiType.builtin_reference(xml_element) == "xs:anyType"
            end

            return true if builtin_any_type?(schema_element.type.to_s)

            schema_element.type.to_s.empty? &&
              schema_element.complex_type.nil? &&
              schema_element.simple_type.nil?
          end

          # @return [Boolean]
          def builtin_any_type?(reference)
            parts = reference.to_s.split(":")
            parts.size == 2 && %w[xs xsd].include?(parts.first) &&
              parts.last == "anyType"
          end

          # Collect all schema attributes from element or type definition
          #
          # @param schema_def [Lutaml::Xsd::Element, Lutaml::Xsd::ComplexType]
          #   Schema definition
          # @param seen [Hash, nil] identity-keyed derivation-walk
          #   guard — a cyclic base chain (A extends B extends A) is
          #   writable in XML but must terminate the walk, not exhaust
          #   the stack (the cyclicRedefineIncludeImportOverride suite
          #   family)
          # @return [Array<Lutaml::Xsd::Attribute>]
          def collect_schema_attributes(schema_def, repository = nil,
                                        xml_element = nil, seen = nil)
            attributes = []
            seen ||= {}.compare_by_identity
            return attributes if schema_def.is_a?(String) ||
              schema_def.is_a?(Lutaml::Xml::Schema::Xsd::SimpleType)

            # For elements, get attributes from type — an xsi:type
            # override replaces the declared type.
            if schema_def.is_a?(Lutaml::Xml::Schema::Xsd::Element)
              override = xsi_override_type(schema_def, repository,
                                           xml_element)
              if override
                return collect_schema_attributes(override, repository,
                                                 xml_element, seen)
              end

              # XSD 1.1 §3.13.3: a matching xs:alternative's type
              # replaces the declared type's attribute surface.
              cta = xml_element &&
                cta_selected_type(xml_element, schema_def, repository)
              type_def = cta || resolve_type(schema_def, repository)
              if type_def
                return collect_schema_attributes(type_def, repository,
                                                 xml_element, seen)
              end
            end

            return attributes if seen.key?(schema_def)

            seen[schema_def] = true

            # For complex types, collect attributes
            attributes.concat(Array(schema_def.attribute)) if schema_def.attribute

            # Handle attribute groups
            if schema_def.attribute_group
              Array(schema_def.attribute_group).each do |group|
                attributes.concat(expand_attribute_group(group, repository))
              end
            end

            # The schema document's defaultAttributes group applies to
            # every complex type declared in it unless the type sets
            # defaultAttributesApply="false" (XSD 1.1 §3.4.2.4).
            if schema_def.is_a?(Lutaml::Xml::Schema::Xsd::ComplexType)
              default_group =
                repository&.default_attribute_group_for(schema_def)
              if default_group
                attributes.concat(expand_attribute_group(default_group,
                                                         repository))
              end
            end

            # Handle complex content
            if schema_def.complex_content
              attributes.concat(
                collect_from_complex_content(
                  schema_def.complex_content, repository
                ),
              )
              part = Array(schema_def.complex_content.extension).first ||
                Array(schema_def.complex_content.restriction).first
              # Base attributes flow through both derivations — a
              # restriction narrows them but cannot drop them (XSD 1.0
              # §3.4.2).
              if part
                attributes.concat(
                  inherited_attributes(part, repository, seen, schema_def),
                )
              end
            end

            # Handle simple content
            if schema_def.simple_content
              attributes.concat(
                collect_from_simple_content(
                  schema_def.simple_content, repository
                ),
              )
              part = Array(schema_def.simple_content.extension).first ||
                Array(schema_def.simple_content.restriction).first
              if part
                attributes.concat(
                  inherited_attributes(part, repository, seen, schema_def),
                )
              end
            end

            override_base_prohibitions(schema_def, attributes)
            # XSD 1.1 §4.2: a conditionally-excluded attribute
            # declaration is inert — it is not declared at this site.
            attributes.select! do |attribute|
              repository.nil? || repository.vc_included?(attribute)
            end
            attributes
          end

          # A derived type's OWN (type-level or derivation-body)
          # non-prohibited declaration for a name overrides the base
          # chain's prohibited (attZ007v: the extension re-adds att1
          # required over Two's prohibited). A restriction body's own
          # prohibited stands against the inherited plain declaration
          # (attZ007i: e2 carrying att1 is invalid).
          #
          # @return [void]
          def override_base_prohibitions(schema_def, attributes)
            own_declarations = Array(schema_def.attribute)
            content = schema_def.complex_content || schema_def.simple_content
            CONTENT_PART_KINDS.each do |kind|
              part = content && Array(content.public_send(kind)).first
              own_declarations += Array(part&.attribute) if part
            end
            own_names = own_declarations
              .reject { |a| a.use.to_s == "prohibited" }
              .map { |a| a.name.to_s }
            attributes.reject! do |a|
              a.use.to_s == "prohibited" &&
                own_names.include?(a.name.to_s) &&
                !own_declarations.include?(a)
            end
          end

          # The base type's attribute set flows into the derived type
          # through extension and restriction alike. The base resolves
          # through the derivation so a redefine body's own base hooks
          # to the original definition.
          #
          # @return [Array<Lutaml::Xml::Schema::Xsd::Attribute>]
          def inherited_attributes(part, repository, seen, owner_type = nil)
            local = part.base.to_s.split(":").last
            return [] if local.to_s.empty?

            base = repository&.resolve_base_type(part.base, owner_type)
            return [] unless base.is_a?(Lutaml::Xml::Schema::Xsd::ComplexType)

            collect_schema_attributes(base, repository, nil, seen)
          end

          # The xsi:type override's type for an instance element, when
          # the override resolves to a named type.
          #
          # @return [Object, nil]
          def xsi_override_type(_schema_element, repository, xml_element)
            return nil unless xml_element

            XsiType.resolve(xml_element, repository)
          end

          # Resolve type from element
          #
          # @param element [Lutaml::Xsd::Element, Lutaml::Xsd::ComplexType]
          #   Schema element — an override-dispatched ComplexType passes
          #   through (addB188's assessed root)
          # @return [Lutaml::Xsd::ComplexType, nil]
          def resolve_type(element, repository = nil)
            return element if element.is_a?(Lutaml::Xml::Schema::Xsd::ComplexType)

            return element.complex_type if element.complex_type
            return nil unless element.type

            resolved = repository&.resolve_type(element)
            resolved if resolved.is_a?(Lutaml::Xml::Schema::Xsd::ComplexType)
          end

          # Expand attribute group reference
          #
          # @param group [Lutaml::Xsd::AttributeGroup] Attribute group
          # @return [Array<Lutaml::Xsd::Attribute>]
          def expand_attribute_group(group, repository = nil, depth = 0)
            return [] if depth > 5
            return [] unless group

            own = (group.name || group.ref).to_s.split(":").last
            # use=prohibited is illegal inside an attributeGroup
            # DEFINITION (attZ015): the suite ignores such members.
            attrs = Array(group.attribute).reject do |attr|
              attr.use.to_s == "prohibited"
            end

            # An attributeGroup may reference other attributeGroups —
            # their declarations flow into the expansion (attgD004). A
            # reference to the group's OWN name inside an xs:redefine
            # body is the §4.2.2 hook to the ORIGINAL definition.
            Array(group.attribute_group).each do |nested_ref|
              local = (nested_ref.ref || nested_ref.name).to_s
                .split(":").last
              declaration =
                if !local.empty? && local == own &&
                    repository&.redefined_original_for(local)
                  repository.redefined_original_for(local)
                else
                  repository&.resolve_attribute_group(local)
                end
              next unless declaration

              attrs.concat(expand_attribute_group(declaration, repository,
                                                  depth + 1))
            end
            return attrs if attrs.any?

            local = (group.ref || group.name).to_s.split(":").last
            declaration = repository&.resolve_attribute_group(local)
            return [] unless declaration

            expand_attribute_group(declaration, repository, depth + 1)
          end

          # Collect attributes from complex content
          #
          # @param complex_content [Lutaml::Xsd::ComplexContent]
          # @param repository [SchemaDefinitionResolver, nil]
          # @return [Array<Lutaml::Xsd::Attribute>]
          def collect_from_complex_content(complex_content, repository = nil)
            collect_from_content(complex_content, repository)
          end

          # Collect attributes from simple content
          #
          # @param simple_content [Lutaml::Xsd::SimpleContent]
          # @param repository [SchemaDefinitionResolver, nil]
          # @return [Array<Lutaml::Xsd::Attribute>]
          def collect_from_simple_content(simple_content, repository = nil)
            collect_from_content(simple_content, repository)
          end

          # Extension and restriction shapes carry both attribute and
          # attributeGroup collections.
          #
          # @param content [Object]
          # @param repository [SchemaDefinitionResolver, nil]
          # @return [Array<Lutaml::Xsd::Attribute>]
          def collect_from_content(content, repository)
            attributes = []

            %i[extension restriction].each do |shape|
              part = content.public_send(shape)
              next unless part

              attributes.concat(Array(part.attribute))
              Array(part.attribute_group).each do |group|
                attributes.concat(expand_attribute_group(group, repository))
              end
            end

            attributes
          end

          # Validate required attributes are present
          #
          # @param xml_element [XmlElement] The element
          # @param schema_attrs [Array<Lutaml::Xsd::Attribute>] Schema attrs
          # @param xml_attrs [Array<XmlAttribute>] XML attributes
          # @param collector [ResultCollector] Result collector
          # @return [void]
          def validate_required_attributes(xml_element, schema_attrs,
                                           resolved_attrs, xml_attrs,
                                           collector)
            schema_attrs.each_with_index do |schema_attr, index|
              next unless attribute_required?(schema_attr)

              # Ref particles carry no name — the resolved declaration
              # does (addC001: ref="xml:base" use="required").
              attr_name = schema_attr.name.to_s
              if attr_name.empty?
                attr_name = resolved_attrs[index]&.name.to_s
              end
              next if attr_name.empty?

              found = xml_attrs.any? { |xa| xa.name == attr_name }
              next if found

              report_error(
                collector,
                code: "required_attribute_missing",
                message: "Required attribute '#{attr_name}' is missing",
                location: xml_element.xpath,
                context: {
                  attribute: attr_name,
                  element: xml_element.name,
                },
                suggestion: "Add attribute: #{attr_name}=\"...\"",
              )
            end
          end

          # Check if attribute is required
          #
          # @param schema_attr [Lutaml::Xsd::Attribute] Schema attribute
          # @return [Boolean]
          def attribute_required?(schema_attr)
            return false unless schema_attr.use

            schema_attr.use == "required"
          end

          # A prohibited attribute is DECLARED but its use is banned:
          # any instance occurrence violates the schema (attF001).
          #
          # @return [void]
          def validate_prohibited_attributes(xml_element, schema_attrs,
                                             xml_attrs, collector,
                                             wildcards: [])
            schema_attrs.each do |schema_attr|
              next unless schema_attr.use.to_s == "prohibited"
              # fixed + prohibited is an illegal declaration combo
              # (attP031): the suite treats the declaration as inert.
              next if schema_attr.fixed

              attr_name = schema_attr.name.to_s
              next if attr_name.empty?

              xml_attr = xml_attrs.find { |xa| xa.name == attr_name }
              next unless xml_attr
              # A wildcard that admits the attribute shadows the
              # prohibition (attZ002): any group admitting (union
              # across layers, intersection within).
              next if wildcards.any? do |group|
                group.all? do |wildcard|
                  wildcard_permits_attribute?(wildcard, xml_element,
                                              xml_attr, nil)
                end
              end

              report_error(
                collector,
                code: "prohibited_attribute_present",
                message: "Attribute '#{attr_name}' is prohibited here " \
                         "but present",
                location: xml_element.xpath,
                context: {
                  attribute: attr_name,
                  element: xml_element.name,
                },
                suggestion: "Remove attribute: #{attr_name}",
              )
            end
          end

          # Validate attribute values
          #
          # @param xml_element [XmlElement] The element
          # @param schema_attrs [Array<Lutaml::Xsd::Attribute>] Schema attrs
          # @param xml_attrs [Array<XmlAttribute>] XML attributes
          # @param collector [ResultCollector] Result collector
          # @return [void]
          def validate_attribute_values(xml_element, schema_attrs, xml_attrs,
                                        collector, repository: nil,
                                        schema_element: nil, raw_attrs: [])
            xml_attrs.each do |xml_attr|
              schema_attr = find_schema_attribute(schema_attrs, xml_attr,
                                                  repository, schema_element)
              next unless schema_attr

              # A ref's use site may carry facets the global declaration
              # lacks (attLa005: ref="x:ga1" fixed="abc" at the use
              # site); the instance value is checked against them too.
              use_site = raw_attrs.find do |r|
                r.name == schema_attr.name ||
                  r.ref.to_s.split(":").last == schema_attr.name
              end
              validate_attribute_value(xml_element, xml_attr, schema_attr,
                                       collector,
                                       repository: repository,
                                       use_site: use_site)
            end
          end

          # Find schema attribute definition for XML attribute
          #
          # @param schema_attrs [Array<Lutaml::Xsd::Attribute>] Schema attrs
          # @param xml_attr [XmlAttribute] XML attribute
          # @param repository [SchemaDefinitionResolver, nil]
          # @return [Lutaml::Xsd::Attribute, nil]
          def find_schema_attribute(schema_attrs, xml_attr, repository = nil,
                                    schema_element = nil)
            matches = schema_attrs.select { |sa| sa.name == xml_attr.name }
            return nil if matches.empty?

            # Local declarations carry their own form/attributeFormDefault
            # resolution, precomputed at index time (attMb/attMc/attLb).
            exact = matches.find do |sa|
              expected = repository&.expected_attribute_namespace(sa)
              (expected || repository&.target_namespace_for(sa).to_s) ==
                xml_attr.namespace_uri.to_s
            end
            return exact if exact

            unqualified = matches.find do |sa|
              xml_attr.namespace_uri.to_s.empty? &&
                repository&.expected_attribute_namespace(sa).to_s.empty? &&
                !repository&.expected_attribute_namespace(sa).nil?
            end
            return unqualified if unqualified

            # attributeFormDefault="qualified": local attributes expect
            # the owner schema's target namespace even unindexed — but
            # never over an explicit form on the declaration itself.
            afq = repository&.attribute_form_default_for(schema_element)
              .to_s == "qualified"
            if afq && xml_attr.namespace_uri.to_s.match?(/\S/)
              tns = repository&.target_namespace_for(schema_element).to_s
              if tns == xml_attr.namespace_uri.to_s
                return matches.find { |sa| sa.form.to_s.empty? }
              end
            end

            # The xml-namespace convention (addB187): a schema imported
            # AS the xml namespace declares its attributes with no
            # target namespace — a name match whose expected namespace
            # is absent serves the xml-qualified instance attribute.
            if xml_attr.namespace_uri == XmlBuiltins::NAMESPACE
              xml_decl = matches.find do |sa|
                repository&.expected_attribute_namespace(sa).nil?
              end
              return xml_decl if xml_decl
            end

            nil
          end

          # A fixed value compares in the value space: whitespace is
          # normalized on both sides per the declared type's whiteSpace
          # facet (addB104: fixed="  123  " with type xs:integer admits
          # "123").
          #
          # @return [Boolean]
          def fixed_value_matches?(value, schema_attr, fixed_override = nil)
            fixed = fixed_override || schema_attr.fixed
            rule = attribute_whitespace_rule(schema_attr)
            return true if canonical_lexical(value, rule) ==
              canonical_lexical(fixed, rule)

            # The lexical forms differ — builtins compare by VALUE
            # SPACE (the float family's INF / +INF spellings are one
            # value; trailing-zero decimals likewise).
            value_space_fixed_equal?(value, fixed, schema_attr)
          end

          # The value-space fallback for the fixed check: the
          # attribute's builtin base resolves a comparison domain and
          # the two lexical forms compare by their canonical keys.
          #
          # @return [Boolean, nil] nil when no builtin domain resolves
          def value_space_fixed_equal?(value, fixed, schema_attr)
            domain = attribute_value_domain(schema_attr)
            return false unless domain

            a = facet_key(value.to_s.strip, domain)
            b = facet_key(fixed.to_s.strip, domain)
            !a.nil? && !b.nil? && a == b
          end

          # The comparison domain of the attribute's builtin base
          # (numeric by default — the float/double/decimal family and
          # their derivations).
          #
          # @return [Symbol, nil]
          def attribute_value_domain(schema_attr)
            reference = schema_attr.type.to_s.split(":").last
            case reference
            when "duration"
              :duration
            when "date", "dateTime", "time", "gYear", "gYearMonth",
                 "gMonth", "gMonthDay", "gDay"
              :temporal
            when "string", "anySimpleType", "normalizedString", "token",
                 "anyURI", "language", "Name", "NCName", "QName",
                 "NOTATION", "boolean", "base64Binary", "hexBinary",
                 "ENTITY", "ID", "IDREF", "NMTOKEN"
              nil
            end || (:numeric if builtin_type_name?(schema_attr.type.to_s))
          end

          # @return [Symbol] :preserve, :replace or :collapse
          def attribute_whitespace_rule(schema_attr)
            reference = schema_attr.type.to_s
            return :preserve unless builtin_type_name?(reference)

            local = reference.split(":").last
            # anySimpleType's whiteSpace is PRESERVE — the ur-simple
            # type canonicalizes nothing.
            return :preserve if ["string", "anySimpleType"].include?(local)
            return :replace if local == "normalizedString"

            :collapse
          end

          # @return [String]
          def canonical_lexical(value, rule)
            case rule
            when :collapse
              xsd_collapse(value)
            when :replace
              value.to_s.gsub(/[\t\n\r]/, " ")
            else
              value.to_s
            end
          end

          # Validate single attribute value
          #
          # @param xml_element [XmlElement] The element
          # @param xml_attr [XmlAttribute] XML attribute
          # @param schema_attr [Lutaml::Xsd::Attribute] Schema attribute
          # @param collector [ResultCollector] Result collector
          # @return [void]
          def validate_attribute_value(xml_element, xml_attr, schema_attr,
                                       collector, repository: nil,
                                       use_site: nil)
            value = xml_attr.value
            fixed = if use_site && !use_site.fixed.nil?
                      use_site.fixed
                    else
                      schema_attr.fixed
                    end

            # Check fixed value constraint
            if fixed
              unless fixed_value_matches?(value, schema_attr, fixed)
                report_error(
                  collector,
                  code: "fixed_attribute_value_mismatch",
                  message: "Attribute '#{xml_attr.name}' must have fixed " \
                           "value '#{fixed}'",
                  location: xml_element.xpath,
                  context: {
                    attribute: xml_attr.name,
                    expected: fixed,
                    actual: value,
                  },
                )
              end
              return
            end

            # Validate against type definition
            validate_attribute_type(xml_element, xml_attr, schema_attr,
                                    collector, repository: repository)
          end

          # Validate attribute type
          #
          # Resolves the attribute's declared type (built-in reference,
          # named simpleType, or inline simpleType) and validates the
          # lexical value against it.
          #
          # @param xml_element [XmlElement] The element
          # @param xml_attr [XmlAttribute] XML attribute
          # @param schema_attr [Lutaml::Xsd::Attribute] Schema attribute
          # @param collector [ResultCollector] Result collector
          # @param repository [SchemaDefinitionResolver, nil]
          # @return [void]
          def validate_attribute_type(xml_element, xml_attr, schema_attr,
                                      collector, repository: nil)
            violation = attribute_type_violation(xml_attr.value, schema_attr,
                                                 repository, 0)
            violation ||= unbound_qname_prefix_violation(
              xml_element, xml_attr.value, schema_attr
            )
            return unless violation

            report_error(
              collector,
              code: violation[:code],
              message: "Attribute '#{xml_attr.name}' " \
                       "#{violation[:message]}",
              location: xml_element.xpath,
              context: { attribute: xml_attr.name }.merge(
                violation[:context] || {},
              ),
            )
          end

          # An xs:QName lexical prefix must be bound in the element's
          # in-scope namespaces (cta0006.n02: saxon undeclared).
          #
          # @return [Hash, nil]
          def unbound_qname_prefix_violation(xml_element, value, schema_attr)
            return nil unless qname_typed_attribute?(schema_attr)

            prefix = qname_prefix(value)
            return nil if prefix.nil? || prefix == "xml"

            namespaces = xml_element.moxml_element.in_scope_namespaces
            bound = namespaces.any? { |ns| ns.prefix.to_s == prefix }
            return nil if bound

            {
              code: "attribute_lexical_violation",
              message: "has value '#{value}' whose QName prefix " \
                       "'#{prefix}' is not bound in scope",
              context: { value: value, prefix: prefix },
            }
          end

          def qname_typed_attribute?(schema_attr)
            return false unless schema_attr.simple_type.nil?

            type_name = schema_attr.type.to_s
            return false unless builtin_type_name?(type_name)

            %w[QName NOTATION].include?(type_name.split(":").last)
          end

          def qname_prefix(value)
            text = value.to_s.strip
            return nil unless text.include?(":")

            prefix, local = text.split(":", 2)
            return nil if local.to_s.empty?

            prefix
          end

          # @return [Hash, nil] nil when the value is valid or the type
          #   cannot be resolved
          def attribute_type_violation(value, schema_attr, repository, depth)
            return nil if depth > 6

            if schema_attr.simple_type
              return simple_type_violation(value, schema_attr.simple_type,
                                           repository, depth + 1)
            end
            return nil unless schema_attr.type.to_s.match?(/\S/)

            type_name = schema_attr.type.to_s
            builtin = repository&.expanded_builtin_reference(
              type_name, schema_attr
            )
            builtin ||= type_name if builtin_type_name?(type_name)
            if builtin
              if builtin.split(":").last == "NOTATION"
                return direct_notation_violation(builtin, value)
              end

              return builtin_violation(builtin, value)
            end

            named = repository&.resolve_named_type(type_name.split(":").last)
            return nil unless simple_type_model?(named)

            simple_type_violation(value, named, repository, depth + 1)
          end

          def simple_type_model?(type)
            type.is_a?(Lutaml::Xsd::SimpleType) ||
              type.is_a?(Lutaml::Xml::Schema::Xsd::SimpleType)
          end

          def builtin_type_name?(type_name)
            type_name.split(":").first.to_s.match?(/xs|xsd\z/)
          end

          # @return [Hash, nil]
          def builtin_violation(type_name, value)
            answer = lexical_answer(type_name, value)
            if answer.nil?
              engine = validation_engine
              answer = engine&.builtin_valid?(type_name, value)
            end
            return nil if answer.nil? || answer

            {
              code: "attribute_lexical_violation",
              message: "has value '#{value}' that is not a valid " \
                       "#{type_name}",
              context: { value: value, type: type_name },
            }
          end

          # XSD 1.0 §3.2.19 / 1.1 §3.3.19: xs:NOTATION cannot be used
          # directly; only a subtype derived with enumeration facets is
          # valid (over027.n01).
          #
          # @return [Hash]
          def direct_notation_violation(type_name, value)
            {
              code: "abstract_notation_type",
              message: "uses #{type_name} directly; only a derived " \
                       "subtype with enumeration facets is valid",
              context: { value: value, type: type_name },
            }
          end

          # @return [Hash, nil]
          def simple_type_violation(value, simple_type, repository, depth)
            return nil if depth > 6

            if simple_type.list
              return list_violation(value, simple_type.list, repository,
                                    depth)
            end
            if simple_type.union
              return union_violation(value, simple_type.union, repository,
                                     depth)
            end

            restriction = simple_type.restriction
            return nil unless restriction

            restriction_violation(value, restriction, repository, depth)
          end

          def list_violation(value, list, repository, depth)
            local = list.item_type.to_s.split(":").last
            item_type = if builtin_type_name?(list.item_type.to_s)
                          nil
                        else
                          repository&.resolve_named_type(local)
                        end
            items = xsd_split(value)
            items.each do |item|
              violation =
                if item_type
                  simple_type_violation(item, item_type, repository,
                                        depth + 1)
                elsif builtin_type_name?(list.item_type.to_s)
                  builtin_violation(list.item_type.to_s, item)
                end
              next unless violation

              return violation.merge(
                message: "has list item '#{item}' that " \
                         "#{violation[:message]}",
              )
            end
            nil
          end

          def union_violation(value, union, repository, depth)
            members = union.member_types.to_s.split(ValueSpace::XSD_WHITESPACE_RUN)
            violations = members.filter_map do |ref|
              if builtin_type_name?(ref)
                builtin_violation(ref, value)
              else
                member = repository&.resolve_named_type(ref.split(":").last)
                next nil unless simple_type_model?(member)

                simple_type_violation(value, member, repository, depth + 1)
              end
            end
            return nil if violations.size < members.size

            violations.first
          end

          def restriction_violation(value, restriction, repository, depth)
            base_violation(value, restriction, repository, depth) ||
              facet_violations(value, restriction, repository, depth).first
          end

          # The restriction's base chain is validated first: a built-in
          # base lexically, a named simpleType base recursively.
          def base_violation(value, restriction, repository, depth)
            base = restriction.base.to_s
            return nil unless base.match?(/\S/)

            if builtin_type_name?(base)
              builtin_violation(base, value)
            else
              named = repository&.resolve_named_type(base.split(":").last)
              return nil unless simple_type_model?(named)

              simple_type_violation(value, named, repository, depth + 1)
            end
          end

          # @return [Array<Hash>] every violated facet (first wins)
          def facet_violations(value, restriction, repository, depth)
            violations = []
            violations << enumeration_violation(value, restriction,
                                                repository)
            violations << pattern_violation(value, restriction, repository)
            unless forbidden_length_base?(restriction, repository, depth)
              violations << length_violation(value, restriction)
            end
            violations << range_violation(value, restriction, repository)
            violations << digits_violation(value, restriction)
            violations.compact
          end

          # Digit-family facets on decimal lexicals: totalDigits bounds
          # the normalized significant digits, fractionDigits the scale
          # (ii01a: -899.990e2 normalizes to 89999.0 — 6 digits past
          # totalDigits=5; ii01b: -63e-4 normalizes to 0.0063 — scale 4
          # past maxScale=3).
          #
          # @return [Hash, nil]
          def digits_violation(value, restriction)
            layout = decimal_digit_layout(value)
            return nil unless layout

            total, frac = layout
            total_limit = Array(restriction.total_digits).first
            if total_limit && total > total_limit.value.to_i
              return {
                code: "attribute_digits_violation",
                message: "has value '#{value}' with #{total} digits, " \
                         "violating totalDigits='#{total_limit.value}'",
                context: { value: value, facet: "totalDigits",
                           bound: total_limit.value },
              }
            end

            frac_limit = Array(restriction.fraction_digits).first
            if frac_limit && frac > frac_limit.value.to_i
              return {
                code: "attribute_digits_violation",
                message: "has value '#{value}' with #{frac} fractional " \
                         "digits, violating " \
                         "fractionDigits='#{frac_limit.value}'",
                context: { value: value, facet: "fractionDigits",
                           bound: frac_limit.value },
              }
            end

            nil
          end

          def forbidden_length_base?(restriction, repository, depth)
            return false if depth > FORBIDDEN_LENGTH_DEPTH_LIMIT

            base = restriction.base.to_s
            return false unless base.match?(/\S/)

            local = base.split(":").last
            return true if FORBIDDEN_LENGTH_BASES.include?(local)

            named = repository&.resolve_named_type(local)
            return false unless simple_type_model?(named)

            named_restriction = named.restriction
            return false unless named_restriction

            forbidden_length_base?(named_restriction, repository,
                                   depth + 1)
          end

          def enumeration_violation(value, restriction, repository)
            allowed = Array(restriction.enumeration).map(&:value)
            return nil if allowed.empty? || allowed.include?(value)

            # Appendix E membership is by VALUE: timezone-shifted
            # spellings of the same instant are members. Unparseable
            # forms never match — the string compare stays
            # authoritative.
            require "date"
            instant = begin
              DateTime.parse(value.to_s)
            rescue StandardError
              nil
            end
            return nil if instant && allowed.any? do |candidate|
              parse_candidate_instant(candidate) == instant
            end

            # precisionDecimal membership is by VALUE too: -0.0 ≡ 0.0,
            # 1e0 ≡ 1.0 in the arbitrary-precision space (pdecimal006).
            if precision_decimal_base?(restriction, repository)
              key = big_decimal_key(value)
              return nil if key && allowed.any? do |candidate|
                big_decimal_key(candidate) == key
              end
            end

            {
              code: "attribute_enumeration_violation",
              message: "has value '#{value}' that is not among " \
                       "#{allowed.map { |v| "'#{v}'" }.join(', ')}",
              context: { value: value, allowed: allowed },
            }
          end

          # @return [DateTime, nil]
          def parse_candidate_instant(text)
            require "date"
            DateTime.parse(text.to_s)
          rescue StandardError
            nil
          end

          def pattern_violation(value, restriction, repository)
            patterns = Array(restriction.pattern)
            return nil if patterns.empty?

            # precisionDecimal's whiteSpace facet is collapse — the
            # pattern matches the normalized lexical (pdecimal007:
            # " NaN " collapses to "NaN").
            candidate = if precision_decimal_base?(restriction, repository)
                          xsd_collapse(value)
                        else
                          value.to_s
                        end
            # Pattern facets on one restriction step are alternatives
            # (XSD Part 2 §4.3.4.4) — p16.
            compiled = patterns.filter_map do |pattern|
              pattern_value = pattern.value || pattern.to_s
              begin
                [pattern_value, XsdRegex.to_regexp(pattern_value)]
              rescue RegexpError
                nil
              end
            end
            return nil if compiled.empty?
            return nil if compiled.any? { |(_, regex)| candidate.match?(regex) }

            pattern_value = compiled.map(&:first).join(" | ")
            {
              code: "attribute_pattern_violation",
              message: "has value '#{value}' that does not match " \
                       "pattern '#{pattern_value}'",
              context: { value: value, pattern: pattern_value },
            }
          end

          def length_violation(value, restriction)
            measured = measured_length(value, restriction)
            length_facet = Array(restriction.length).first
            if length_facet && measured != length_facet.value.to_i
              return length_failure(value, "length", length_facet.value)
            end

            min_length = Array(restriction.min_length).first
            if min_length && measured < min_length.value.to_i
              return length_failure(value, "minLength", min_length.value)
            end

            max_length = Array(restriction.max_length).first
            return nil unless max_length && measured > max_length.value.to_i

            length_failure(value, "maxLength", max_length.value)
          end

          def length_failure(value, facet, bound)
            {
              code: "attribute_length_violation",
              message: "has value '#{value}' whose length violates " \
                       "#{facet}='#{bound}'",
              context: { value: value, facet: facet, bound: bound },
            }
          end

          def range_violation(value, restriction, repository)
            # nil domain (plain numeric/unknown bases) compares
            # numerically via facet_key's fallback, mirroring the
            # element-side range check. A precisionDecimal base chain
            # compares arbitrary-precision (pdecimal003: Float rounds
            # -4.999999999999999999999 to exactly -5.0).
            key_of = if precision_decimal_base?(restriction, repository)
                       method(:big_decimal_key)
                     else
                       domain = range_domain(restriction.base)
                       ->(v) { facet_key(v, domain) }
                     end
            RANGE_FACETS.each do |facet, compare|
              facet_values = Array(restriction.public_send(facet))
              next if facet_values.empty?

              bound = facet_values.first.value
              value_key = key_of.call(value)
              bound_key = key_of.call(bound)
              next unless value_key && bound_key
              next if compare.call(value_key, bound_key)

              return {
                code: "attribute_range_violation",
                message: "has value '#{value}' that violates " \
                         "#{facet}='#{bound}'",
                context: { value: value, facet: facet, bound: bound },
              }
            end
            nil
          end

          # Whether the restriction's base chain reaches
          # xs:precisionDecimal (the value space whose comparisons need
          # arbitrary precision).
          #
          # @return [Boolean]
          def precision_decimal_base?(restriction, repository, depth = 0)
            return false if depth > 6

            base = restriction.base.to_s
            return false unless base.match?(/\S/)

            local = base.split(":").last
            return true if local == "precisionDecimal"

            named = repository&.resolve_named_type(local)
            return false unless simple_type_model?(named)

            named_restriction = named.restriction
            return false unless named_restriction

            precision_decimal_base?(named_restriction, repository,
                                    depth + 1)
          end

          # Validate no unexpected attributes
          #
          # @param xml_element [XmlElement] The element
          # @param schema_attrs [Array<Lutaml::Xsd::Attribute>] Schema attrs
          # @param xml_attrs [Array<XmlAttribute>] XML attributes
          # @param collector [ResultCollector] Result collector
          # @param wildcard [AnyAttribute, nil] xs:anyAttribute declaration
          # @param repository [SchemaDefinitionResolver, nil]
          # @return [void]
          def validate_no_unexpected_attributes(xml_element, schema_attrs,
                                                xml_attrs, collector,
                                                wildcards: [], repository: nil,
                                                schema_element: nil)
            xml_attrs.each do |xml_attr|
              next if spec_namespace_attribute?(xml_attr)

              schema_attr = find_schema_attribute(schema_attrs, xml_attr,
                                                  repository, schema_element)
              next if schema_attr

              # Lax CTA admission: an attribute declared by one of the
              # element declaration's alternative types is content the
              # alternative surfaces; the engine (additive, authoritative
              # for the composition) still rejects non-selected
              # applications (vc_007_3).
              next if alternative_declares_attribute?(schema_element,
                                                      xml_attr, repository)

              admitted, strict_undeclared =
                wildcard_admission(xml_attr, xml_element, wildcards,
                                   repository)

              if admitted
                report_wildcard_finding(xml_element, xml_attr, collector,
                                        strict_undeclared, repository,
                                        wildcards: wildcards)
                next
              end

              report_error(
                collector,
                code: "unexpected_attribute",
                message: "Attribute '#{xml_attr.qualified_name}' is not " \
                         "allowed here",
                location: xml_element.xpath,
                context: {
                  attribute: xml_attr.qualified_name,
                  element: xml_element.name,
                },
                suggestion: suggest_similar_attribute(xml_attr, schema_attrs),
              )
            end
          end

          # Whether one of the element declaration's type alternatives
          # declares the attribute: its type resolves to a complex type
          # whose attribute surface carries the local name (direct,
          # ref, or attribute-group members).
          #
          # @return [Boolean]
          def alternative_declares_attribute?(schema_element, xml_attr,
                                              repository)
            return false unless
              schema_element.is_a?(Lutaml::Xml::Schema::Xsd::Element)

            Array(schema_element.alternative).any? do |candidate|
              type = repository&.resolve_named_type(
                candidate.type.to_s.split(":").last,
              )
              next false unless
                type.is_a?(Lutaml::Xml::Schema::Xsd::ComplexType)

              collect_schema_attributes(type, repository).any? do |attr|
                attr.name.to_s == xml_attr.name
              end
            end
          end

          # xmlns declarations, xsi, and the xml: builtins (lang, base,
          # space — declared by the spec, not by the schema document)
          # are not content.
          #
          # @return [Boolean]
          def spec_namespace_attribute?(xml_attr)
            return true if xml_attr.name == "xmlns" ||
              xml_attr.prefix == "xmlns"

            return true if xml_attr.namespace_uri == XSI_NAMESPACE

            xml_attr.namespace_uri == XmlBuiltins::NAMESPACE &&
              XmlBuiltins.attribute(xml_attr.name)
          end

          # The derivation's wildcard GROUPS admit: ACROSS groups
          # (derivation layers) any group admits the attribute — the
          # extension union; WITHIN a group every wildcard must admit —
          # same-type wildcards intersect (wildZ013b/c/e). A strict
          # wildcard in an admitting group still demands a declaration.
          #
          # Under 1.1 an EXTENSION merges the layers by the spec's
          # attribute-wildcard union (§3.4.6.2): the namespace sets
          # unite, the excluded-name sets intersect — an attribute one
          # layer excludes but another admits survives (wild083).
          #
          # @return [Array(Boolean, Boolean)] [admitted, strict_undeclared]
          def wildcard_admission(xml_attr, xml_element, wildcards, repository)
            if wildcard_union_semantics?(xml_element, repository)
              return wildcard_union_admission(xml_attr, xml_element,
                                              wildcards, repository)
            end

            admitted = false
            strict_undeclared = false
            wildcards.each do |group|
              next unless group.all? do |wildcard|
                wildcard_permits_attribute?(wildcard, xml_element,
                                            xml_attr, repository)
              end

              admitted = true
              group.each do |wildcard|
                next unless wildcard_process_mode(wildcard) == "strict" &&
                  !attribute_declared?(xml_attr, repository)

                strict_undeclared = true
              end
            end
            [admitted, strict_undeclared]
          end

          # Whether the declaration's type derivation merges its
          # attribute wildcards by the 1.1 EXTENSION union: the 1.1
          # schema version, and a complex-content extension at the head
          # of the derivation chain collect_any_attribute walked.
          #
          # @return [Boolean]
          def wildcard_union_semantics?(xml_element, repository)
            return false unless
              schema_version == ValidationConfiguration::XSD_11
            return false unless repository

            declaration = repository.resolve(xml_element.name,
                                             xml_element.namespace_uri)
            type = declaration && repository.type_of(declaration)
            extension = type&.complex_content&.extension
            extension&.base.to_s.match?(/\S/)
          end

          # The union admission: the namespace sets unite across
          # layers, the excluded-name sets intersect. strict/undeclared
          # findings follow the strict wildcards of an ns-admitting
          # layer.
          #
          # @return [Array(Boolean, Boolean)] [admitted, strict_undeclared]
          def wildcard_union_admission(xml_attr, xml_element, wildcards,
                                       repository)
            return [false, false] if wildcards.empty?

            ns = xml_attr.namespace_uri.to_s
            name = xml_attr.name.to_s
            layers = wildcards.map do |group|
              {
                ns_admits: group.any? do |wildcard|
                  wildcard_namespace_admits_attribute?(wildcard,
                                                       xml_element,
                                                       xml_attr,
                                                       repository)
                end,
                excludes: group.all? do |wildcard|
                  wildcard_qname_excluded_attribute?(wildcard, name, ns,
                                                     repository)
                end,
              }
            end
            admitted = layers.any? { |layer| layer[:ns_admits] } &&
              !layers.all? { |layer| layer[:excludes] }
            strict_undeclared = false
            wildcards.each do |group|
              next unless group.any? do |wildcard|
                wildcard_namespace_admits_attribute?(wildcard, xml_element,
                                                     xml_attr, repository)
              end

              group.each do |wildcard|
                next unless wildcard_process_mode(wildcard) == "strict" &&
                  !attribute_declared?(xml_attr, repository)

                strict_undeclared = true
              end
            end
            [admitted, strict_undeclared]
          end

          # An admitted wildcard attribute reports the strict-undeclared
          # finding when strict demanded a declaration, then runs the
          # lax obligation (XSD 1.0 §3.10.4): a wildcard-governed
          # attribute whose declaration IS available (in the attribute's
          # own namespace) is validated against it — duration028: the
          # lax-governed "P" must still hit its global xs:duration
          # declaration.
          #
          # @return [void]
          def report_wildcard_finding(xml_element, xml_attr, collector,
                                      strict_undeclared, repository,
                                      wildcards: [])
            if strict_undeclared
              report_error(
                collector,
                code: "wildcard_undeclared_attribute",
                message: "Attribute '#{xml_attr.qualified_name}' " \
                         "matches xs:anyAttribute with " \
                         "processContents=strict but is not declared",
                location: xml_element.xpath,
                context: { attribute: xml_attr.qualified_name },
              )
            end

            return if skip_governed_wildcard_attribute?(
              xml_attr, xml_element, wildcards, repository
            )

            found = wildcard_declaration(xml_attr, repository)
            return unless found

            validate_attribute_value(xml_element, xml_attr, found,
                                     collector, repository: repository)
          end

          # @return [Boolean]
          def skip_governed_wildcard_attribute?(xml_attr, xml_element,
                                                wildcards, repository)
            admitting = wildcards.flat_map do |group|
              next [] unless group.all? do |wildcard|
                wildcard_permits_attribute?(wildcard, xml_element, xml_attr,
                                            repository)
              end

              group
            end
            !admitting.empty? && admitting.all? do |wildcard|
              wildcard_process_mode(wildcard) == "skip"
            end
          end

          # Whether the loaded lutaml-model parses xs:anyAttribute on
          # complexType (the mapping landed after 0.8.121); probed once
          # with a minimal schema.
          def complex_type_wildcard_support?
            @complex_type_wildcard_support ||= begin
              probe = Lutaml::Xml::Schema::Xsd.parse(PROBE_SCHEMA)
              !probe.complex_type.first.any_attribute.nil?
            rescue StandardError
              false
            end
          end

          # The attribute wildcards governing a type: the derivation
          # UNION — a base type's wildcard stays in force beside the
          # extension's own (ctH011: ##local base + ##other extension).
          #
          # @return [Array<Array<AnyAttribute>>] wildcard GROUPS: one
          #   group per derivation layer (the base's groups stay beside
          #   the derived layer — the extension union, wildZ013b/c);
          #   wildcards INSIDE one group are same-type and intersect
          #   (wildZ013e: intersection1's two attributeGroup refs give
          #   set(b, c), rejecting what ##other alone would admit).
          def collect_any_attribute(schema_def, repository = nil,
                                    xml_element = nil, seen = nil)
            seen ||= {}.compare_by_identity
            return [] if schema_def.is_a?(Lutaml::Xml::Schema::Xsd::SimpleType)

            if schema_def.is_a?(Lutaml::Xml::Schema::Xsd::Element)
              override = xsi_override_type(schema_def, repository,
                                           xml_element)
              if override
                return collect_any_attribute(override, repository,
                                             xml_element, seen)
              end

              type_def = resolve_type(schema_def, repository)
              if type_def
                return collect_any_attribute(type_def, repository, nil,
                                             seen)
              end
            end
            return [] unless schema_def

            # A cyclic base chain terminates the derivation walk (the
            # attribute walk's guard, same suite family).
            return [] if seen.key?(schema_def)

            seen[schema_def] = true

            own = []
            complex_wildcard = schema_def.any_attribute if
              schema_def.is_a?(Lutaml::Xml::Schema::Xsd::ComplexType) &&
                complex_type_wildcard_support?
            own << complex_wildcard if complex_wildcard

            # A wildcard nested in an attributeGroup DECLARATION reaches
            # the type only through the group's resolution — the type's
            # ref particle carries no children of its own (attgD019).
            Array(schema_def.attribute_group).each do |group|
              Array(group.any_attribute).each do |wildcard|
                own << wildcard
              end

              collect_group_wildcards(group, repository, own, 0)
            end

            if schema_def.is_a?(Lutaml::Xml::Schema::Xsd::ComplexType)
              default_group =
                repository&.default_attribute_group_for(schema_def)
              if default_group
                Array(default_group.any_attribute).each do |wildcard|
                  own << wildcard
                end
                collect_group_wildcards(default_group, repository, own, 0)
              end
            end

            CONTENT_KINDS.each do |content_kind|
              content = schema_def.public_send(content_kind)
              next unless content

              CONTENT_PART_KINDS.each do |part_kind|
                Array(content.public_send(part_kind)).each do |part|
                  Array(part.any_attribute).each do |wildcard|
                    own << wildcard
                  end
                  # An attributeGroup REF inside the derivation body
                  # carries the wildcard the type presents (wildZ013b:
                  # the extension's attG2-51 ref).
                  Array(part.attribute_group).each do |group_ref|
                    collect_group_wildcards(group_ref, repository, own, 0)
                  end
                end
              end
            end

            # The base type's wildcard flows into the derived type
            # through extension and restriction alike — as its own
            # layer beside the derived one.
            base = derivation_base(schema_def, repository)
            groups = if base
                       collect_any_attribute(base, repository, nil,
                                             seen)
                     else
                       []
                     end
            groups.unshift(own) unless own.empty?
            groups
          end

          # The wildcards of an attributeGroup reference's DECLARATION,
          # following nested attributeGroup refs (depth-guarded). Each
          # wildcard records its declaring group's effective target
          # namespace for the ##other evaluation.
          #
          # @return [void]
          def collect_group_wildcards(group, repository, wildcards, depth)
            return if depth > 5

            local = (group.ref || group.name).to_s.split(":").last
            return if local.to_s.empty?

            declaration = repository&.resolve_attribute_group(local)
            return unless declaration

            Array(declaration.any_attribute).each do |wildcard|
              wildcards << wildcard
              wildcard_owner_tns[wildcard] =
                repository&.target_namespace_for(declaration)
            end

            Array(declaration.attribute_group).each do |nested|
              collect_group_wildcards(nested, repository, wildcards,
                                      depth + 1)
            end
          end

          # The named base type of the derivation shape, when present.
          #
          # @return [Lutaml::Xml::Schema::Xsd::ComplexType, nil]
          def derivation_base(schema_def, repository)
            CONTENT_KINDS.each do |content_kind|
              content = schema_def.public_send(content_kind)
              next unless content

              CONTENT_PART_KINDS.each do |part_kind|
                part = Array(content.public_send(part_kind)).first
                next unless part

                local = part.base.to_s.split(":").last
                next if local.to_s.empty?

                base = repository&.resolve_base_type(part.base, schema_def)
                return base if base.is_a?(Lutaml::Xml::Schema::Xsd::ComplexType)
              end
            end

            nil
          end

          # Whether an xs:anyAttribute wildcard's namespace constraint
          # admits the attribute (attributes default to unqualified, so
          # ##local is the common admission). The 1.1 additions ride the
          # shared machinery: notNamespace complements the namespace
          # set; notQName removes exact names and globally declared
          # ones (##defined).
          #
          # @return [Boolean]
          def wildcard_permits_attribute?(wildcard, parent, xml_attr,
                                          repository)
            wildcard_namespace_admits_attribute?(wildcard, parent, xml_attr,
                                                 repository) &&
              !wildcard_qname_excluded_attribute?(wildcard,
                                                  xml_attr.name.to_s,
                                                  xml_attr.namespace_uri.to_s,
                                                  repository)
          end

          # The namespace-set half of the attribute admission: the 1.0
          # namespace list or the 1.1 notNamespace complement.
          #
          # @return [Boolean]
          def wildcard_namespace_admits_attribute?(wildcard, parent, xml_attr,
                                                   repository)
            ns = xml_attr.namespace_uri.to_s
            # The WILDCARD's own declaration namespace — a chameleon
            # document's ##other evaluates against its own (absent)
            # target, not the includer's (wildZ013c).
            target =
              if wildcard_owner_tns.key?(wildcard)
                wildcard_owner_tns[wildcard].to_s
              else
                content_target_namespace(parent, repository).to_s
              end
            wildcard_namespace_admits?(wildcard, ns, target, target)
          end

          # The notQName exclusions of an ATTRIBUTE wildcard: QName
          # items (through the wildcard's own document's bindings,
          # unprefixed = unqualified) and ##defined over the schema's
          # global attributes. ##definedSibling is an element-wildcard
          # token (attributes have no particle siblings).
          #
          # @return [Boolean]
          def wildcard_qname_excluded_attribute?(wildcard, name, attr_ns,
                                                 repository)
            items = wildcard.not_qname.to_s
            return false unless items.match?(/\S/)

            items.split(/\s+/).any? do |item|
              case item
              when "##defined"
                repository&.global_attribute_declared?(name,
                                                       attr_ns) || false
              when "##definedSibling"
                false
              else
                prefix, local = item.split(":", 2)
                if local.nil?
                  item_ns = ""
                  item_name = prefix
                else
                  item_ns =
                    repository&.qname_prefix_namespace(wildcard,
                                                       prefix).to_s
                  item_name = local
                end
                item_name == name && item_ns == attr_ns
              end
            end
          end

          # The effective target namespace of each collected wildcard's
          # DECLARING attributeGroup (identity-keyed — equal-valued
          # wildcards eql? together). Untracked wildcards fall back to
          # the element declaration's namespace.
          #
          # @return [Hash]
          def wildcard_owner_tns
            @wildcard_owner_tns ||= {}.compare_by_identity
          end

          # Whether a strict-wildcard attribute resolves to a global
          # declaration in the attribute's OWN namespace — the
          # unique-name fallback may not answer for a different
          # namespace (wildO006: unprefixed attribute, {ns}name declared).
          #
          # @return [Boolean]
          def attribute_declared?(xml_attr, repository)
            return true if repository.nil?

            !wildcard_declaration(xml_attr, repository).nil?
          end

          # The global declaration the wildcard-governed attribute
          # resolves to, resolved in the attribute's OWN namespace and
          # checked against the declaration's expected namespace
          # (duration028's lax obligation uses it for value validation).
          #
          # @return [Lutaml::Xml::Schema::Xsd::Attribute, nil]
          def wildcard_declaration(xml_attr, repository)
            return nil if repository.nil?

            declaration = repository.resolve_attribute(
              xml_attr.name, xml_attr.namespace_uri
            )
            return nil unless declaration

            expected = repository.expected_attribute_namespace(declaration)
            if expected.nil? ||
                expected == xml_attr.namespace_uri.to_s
              declaration
            end
          end

          # Target namespace of the schema owning the parent's declaration.
          #
          # @return [String, nil]
          def content_target_namespace(parent, repository)
            return nil unless repository

            declaration = repository.resolve(parent.name,
                                             parent.namespace_uri)
            repository.target_namespace_for(declaration) if declaration
          end

          # Suggest similar attribute name
          #
          # @param xml_attr [XmlAttribute] XML attribute
          # @param schema_attrs [Array<Lutaml::Xsd::Attribute>] Schema attrs
          # @return [String, nil]
          def suggest_similar_attribute(_xml_attr, schema_attrs)
            return nil if schema_attrs.empty?

            # Simple suggestion based on available attributes
            attr_names = schema_attrs.filter_map(&:name)
            return nil if attr_names.empty?

            "Did you mean one of: #{attr_names.join(', ')}?"
          end
        end
      end
    end
  end
end
