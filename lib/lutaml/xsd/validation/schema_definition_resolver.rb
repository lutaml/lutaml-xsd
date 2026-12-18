# frozen_string_literal: true

module Lutaml
  module Xsd
    module Validation
      # Resolves instance elements to their schema declarations for the
      # rule engine's element-scoped dispatch.
      #
      # Indexes top-level and inline element declarations across the
      # repository's schemas. Namespace matching is strict (a target
      # namespace matches only itself; no-namespace schemas match
      # no-namespace instances) with a unique-name fallback for corpora
      # whose instances omit namespaces.
      #
      # Deliberately not resolved here (rule-engine backlog): dynamic
      # typing via xsi:type and derivation closure.
      class SchemaDefinitionResolver
        # Nested particle accessors per container class — all are declared
        # model attributes (lutaml-model 0.8.114+), so dispatch is by
        # class rather than duck-typed probing. Sequence/Choice cannot
        # nest xs:all, and only xs:all carries bare elements.
        CONTAINER_NESTED_KINDS = {
          Lutaml::Xml::Schema::Xsd::ComplexType => %i[sequence choice all],
          Lutaml::Xml::Schema::Xsd::ExtensionComplexContent =>
            %i[sequence choice all],
          Lutaml::Xml::Schema::Xsd::RestrictionComplexContent =>
            %i[sequence choice all],
          Lutaml::Xml::Schema::Xsd::Group => %i[sequence choice all],
          Lutaml::Xml::Schema::Xsd::Sequence => %i[sequence choice],
          Lutaml::Xml::Schema::Xsd::Choice => %i[sequence choice],
          Lutaml::Xml::Schema::Xsd::All => [].freeze,
        }.freeze
        CONTAINER_LEAF_KINDS = {
          Lutaml::Xml::Schema::Xsd::Sequence => %i[element any group],
          Lutaml::Xml::Schema::Xsd::Choice => %i[element any group],
          Lutaml::Xml::Schema::Xsd::All => %i[element].freeze,
        }.freeze
        CONTENT_KINDS = %i[complex_content simple_content].freeze
        IDENTITY_CONSTRAINT_KINDS = %i[key unique keyref].freeze
        CONTENT_PART_KINDS = %i[extension restriction].freeze

        # The XSD constraining facets this processor implements —
        # names outside the set are unavailable for the §4.2 facet
        # conditions.
        AVAILABLE_FACETS = %w[
          length minLength maxLength pattern enumeration whiteSpace
          totalDigits fractionDigits maxInclusive maxExclusive
          minInclusive minExclusive explicitTimezone assertions
          minScale maxScale
        ].freeze

        # Child accessors the xmlns-descend walks per container class.
        DESCEND_CONTAINER_ACCESSORS = {
          Lutaml::Xml::Schema::Xsd::Schema =>
            %i[element complex_type simple_type attribute attribute_group
               group import include redefine],
          Lutaml::Xml::Schema::Xsd::ComplexType =>
            %i[sequence choice all group complex_content simple_content],
          Lutaml::Xml::Schema::Xsd::ExtensionComplexContent =>
            %i[sequence choice all group],
          Lutaml::Xml::Schema::Xsd::RestrictionComplexContent =>
            %i[sequence choice all group],
          Lutaml::Xml::Schema::Xsd::ComplexContent =>
            %i[extension restriction],
          Lutaml::Xml::Schema::Xsd::SimpleContent =>
            %i[extension restriction],
          Lutaml::Xml::Schema::Xsd::Sequence =>
            %i[element any sequence choice group],
          Lutaml::Xsd::Sequence =>
            %i[element any sequence choice group],
          Lutaml::Xml::Schema::Xsd::Choice =>
            %i[element any sequence choice group],
          Lutaml::Xsd::Choice =>
            %i[element any sequence choice group],
          Lutaml::Xml::Schema::Xsd::All => %i[element any],
          Lutaml::Xsd::All => %i[element any],
        }.freeze

        def initialize(repository)
          @repository = repository
          @namespaces = {}.compare_by_identity
          @expected_namespaces = {}.compare_by_identity
          @block_defaults = {}.compare_by_identity
          @declaration_kinds = {}.compare_by_identity
          @attribute_form_defaults = {}.compare_by_identity
          @expected_attribute_namespaces = {}.compare_by_identity
          @named_types = {}
          @attributes = Hash.new { |hash, key| hash[key] = [] }
          @attribute_groups = {}
          # The Schema document each complex type declaration belongs
          # to: schema-level defaults (defaultOpenContent,
          # defaultAttributes) apply only to types declared in the
          # document that carries them (XSD 1.1 §3.4.2.3.3 clause 5 —
          # the "<schema> ancestor").
          @owner_schemas = {}.compare_by_identity
          @redefined_originals = {}
          # Parsed xs:redefine target documents: their named types back
          # the redefined bodies (schT3: b-ct/b-st live in the target,
          # which the repository does not hold). Names a redefine BODY
          # redefines are NOT served from the target: the body is the
          # effective type and is not resolvable here, so those keep
          # the lenient unresolvable path (idF/idG/idH class).
          @redefined_targets = []
          @redefined_body_names = []
          # Redefine SIMPLE-type bodies: the body is the effective type
          # for every reference to the name (§4.2.2 — redefine modifies
          # the schema as a whole, including target-document
          # components; stZ033: the target doc's own b2 carries the
          # redefined enumeration). The facet walk never recurses into
          # named bases, so the body's base reference terminates here.
          @redefined_simple_bodies = {}
          # Redefine COMPLEX-type bodies: the body is the effective
          # type for every reference to the name (§4.2.2); its
          # self-referencing base names the ORIGINAL target declaration
          # (the self-base hook) — originals are identity-keyed.
          @redefined_complex_bodies = {}
          @redefined_complex_originals = {}.compare_by_identity
          # Redefine GROUP bodies: the body is the effective definition
          # for every reference to the name (§4.2.2 — same principle as
          # the simple-type bodies; mgO006/034: the body's choice(e1)
          # replaces the target's all(...)).
          @redefined_groups = {}
          @redefined_group_self_refs = {}.compare_by_identity
          # Exact namespaces for PREFIXED ref particles, from the
          # owning schema's xmlns declarations (lutaml-model 0.8.167
          # retains them — #1131). The prefix IS the semantics: a ref
          # names the declaration its prefix binds, exactly.
          @ref_namespaces = {}.compare_by_identity
          # Each wildcard's declaring document (identity-keyed) and
          # that document's prefix bindings — notQName's QName items
          # and ##targetNamespace resolve there.
          @wildcard_owner_schemas = {}.compare_by_identity
          @elements = index_elements
        end

        # Whether the declaration is a top-level (global) element —
        # global declarations govern qualified use only.
        #
        # @param element [Object]
        # @return [Boolean]
        def top_level_declaration?(element)
          @declaration_kinds[element] == :top
        end

        # The owning schema's blockDefault for a declaration — the
        # schema-wide default when the element carries no explicit
        # block (XSD 1.0 §3.3.2).
        #
        # @param element [Object]
        # @return [String, nil]
        def block_default_for(element)
          @block_defaults[element]
        end

        # The owning schema's attributeFormDefault for a declaration —
        # local attributes expect the schema's target namespace when it
        # is "qualified" (XSD 1.0 §3.2.2).
        #
        # @param element [Object]
        # @return [String, nil]
        def attribute_form_default_for(element)
          @attribute_form_defaults[element]
        end

        # The instance namespace an attribute declaration expects:
        # precomputed from the declaration's form and the owner schema's
        # attributeFormDefault; globals resolve qualified.
        #
        # @param attribute [Object]
        # @return [String, nil]
        def expected_attribute_namespace(attribute)
          @expected_attribute_namespaces[attribute]
        end

        # Named attribute-group declaration by local name (for
        # xs:attributeGroup ref expansion in the attribute walk).
        #
        # @param local_name [String]
        # @return [Lutaml::Xml::Schema::Xsd::AttributeGroup, nil]
        def resolve_attribute_group(local_name)
          @attribute_groups[local_name]
        end

        # The pre-redefinition declaration of an attributeGroup that an
        # xs:redefine replaced — the target of the redefining body's
        # self-reference hook.
        #
        # @param local_name [String]
        # @return [Object, nil]
        def redefined_original_for(local_name)
          @redefined_originals[local_name]
        end

        # Whether a PROHIBITED declaration of the local name exists
        # anywhere in the package — global attributes, attributeGroup
        # members (definitions included, even where the walk filters
        # them), and complexType attribute lists including content
        # parts (attP031's fixed+prohibited combo, attZ015's
        # definition-filtered prohibition). The engine's strict
        # re-check arbitrates against this: the prohibition is the
        # suite-ignored inert combo class, not an undeclared attribute.
        #
        # @param local_name [String]
        # @return [Boolean]
        def prohibited_attribute_anywhere?(local_name)
          @prohibited_attributes[local_name]
        end

        # Owner schema's target namespace for a resolved declaration
        # (parsed element models carry no owner-schema link).
        #
        # @param schema_element [Object]
        # @return [String, nil]
        def target_namespace_for(schema_element)
          @namespaces[schema_element]
        end

        # The schema documents the repository holds — identity-
        # constraint XPaths resolve their prefixes against the owner
        # document's declarations (target_namespace_prefix), so rules
        # consult the documents, not just resolved declarations.
        #
        # @return [Array<Lutaml::Xml::Schema::Xsd::Schema>]
        def schemas
          @schemas ||= @repository.all_schemas.values
        end

        # The Schema document a type or element declaration belongs to.
        #
        # @param declaration [Object]
        # @return [Lutaml::Xml::Schema::Xsd::Schema, nil]
        def owner_schema_for(declaration)
          @owner_schemas[declaration]
        end

        # The base URI of a schema document as a file URI, for
        # static-base-uri() in CTA conditions.
        #
        # @param schema [Lutaml::Xml::Schema::Xsd::Schema, nil]
        # @return [String, nil]
        def source_uri_for(schema)
          return nil unless schema

          path = @repository.source_path_for(schema)
          return nil if path.to_s.empty?

          "file://#{File.expand_path(path)}"
        rescue StandardError
          nil
        end

        # The assertion facets (xs:assert on complex types or their
        # content parts, xs:assertion on simple type restrictions) that
        # constrain the declaration's effective type, including base
        # chains.
        #
        # @param declaration [Lutaml::Xml::Schema::Xsd::Element]
        # @return [Array<Object>]
        AssertionEntry = Struct.new(:assertion, :simple_facet,
                                    keyword_init: true)

        def assertion_entries_for_declaration(declaration)
          return [] unless
            declaration.is_a?(Lutaml::Xml::Schema::Xsd::Element)

          result = []
          collect_assertions(
            declaration_type(declaration),
            result,
            {}.compare_by_identity,
            0,
          )
          result
        end

        def assertions_for_declaration(declaration)
          assertion_entries_for_declaration(declaration).map(&:assertion)
        end

        # The attribute group named by the owning schema's
        # defaultAttributes QName (resolved through the schema
        # document's xmlns bindings), when the type's
        # defaultAttributesApply is not false (XSD 1.1 §3.4.2.4).
        #
        # @param complex_type [Lutaml::Xml::Schema::Xsd::ComplexType]
        # @return [Lutaml::Xml::Schema::Xsd::AttributeGroup, nil]
        def default_attribute_group_for(complex_type)
          return nil unless
            complex_type.is_a?(Lutaml::Xml::Schema::Xsd::ComplexType)

          apply = complex_type.default_attributes_apply
          return nil if apply == false || apply.to_s == "false"

          schema = @owner_schemas[complex_type]
          return nil unless
            schema.is_a?(Lutaml::Xml::Schema::Xsd::Schema)

          qname = schema.default_attributes.to_s.strip
          return nil if qname.empty?

          resolve_default_attribute_group(qname, schema)
        end

        # The QName named by the defaultAttributes attribute resolves
        # against the schema document's own xmlns bindings (an
        # unprefixed name takes the default namespace).
        #
        # @return [Lutaml::Xml::Schema::Xsd::AttributeGroup, nil]
        def resolve_default_attribute_group(qname, schema)
          if qname.include?(":")
            prefix, local = qname.split(":", 2)
          else
            prefix = nil
            local = qname
          end
          local = local.to_s
          return nil if local.empty?

          group = @attribute_groups[local]
          return nil unless group

          declarations = schema.xmlns_declarations
          return group unless declarations.is_a?(Hash)

          wanted = declarations[prefix].to_s
          return nil unless @namespaces[group].to_s == wanted

          group
        end

        # The namespace a conforming instance element carries for this
        # declaration: the owner schema's target namespace for qualified
        # forms, none for unqualified ones. Global declarations are
        # always qualified; local declarations follow form, defaulting
        # to the schema's elementFormDefault.
        #
        # @param element [Object]
        # @return [String, nil]
        def expected_namespace_for(element)
          return @namespaces[element] unless @expected_namespaces.key?(element)

          @expected_namespaces[element]
        end

        # The namespace-EXACT resolution — no unique-name fallback. The
        # lax anyType-content decision (errC007) and other
        # namespace-strict consumers use it.
        #
        # @param name [String] local element name
        # @param namespace_uri [String, nil] instance element namespace
        # @return [Lutaml::Xml::Schema::Xsd::Element, nil]
        def resolve_strict(name, namespace_uri)
          return nil if name.nil? || name.empty?

          candidates = @elements[name]
          return nil if candidates.empty?

          exact = candidates.find do |_element, namespace, _kind|
            namespace_matches?(namespace, namespace_uri)
          end
          exact&.first
        end

        # All element declarations indexed under the name (every
        # candidate, including version-conditioned siblings), in the
        # instance element's namespace when the index has a match.
        #
        # @param name [String] local element name
        # @param namespace_uri [String, nil] instance element namespace
        # @return [Array<Lutaml::Xml::Schema::Xsd::Element>]
        def declarations_named(name, namespace_uri)
          return [] if name.nil?

          candidates = @elements[name] || []
          exact = candidates.select do |_element, namespace, _kind|
            namespace_matches?(namespace, namespace_uri)
          end
          return exact.map(&:first) unless exact.empty?

          namespace_uri.to_s.empty? ? candidates.map(&:first) : []
        end

        # Whether the type reference names xs:anyType.
        #
        # @param reference [String]
        # @return [Boolean]
        def builtin_any_type?(reference)
          parts = reference.to_s.split(":")
          %w[xs xsd].include?(parts.first) && parts.last == "anyType"
        end

        # @param name [String] local element name
        # @param namespace_uri [String, nil] instance element namespace
        # @return [Lutaml::Xml::Schema::Xsd::Element, nil]
        def resolve(name, namespace_uri)
          exact = resolve_strict(name, namespace_uri)
          return exact if exact

          # Unique-name fallback for instances that omit namespaces even
          # though the schema declares one. A foreign namespace never
          # falls back.
          return nil unless namespace_uri.to_s.empty?

          candidates = @elements[name]
          return nil if candidates.empty?

          candidates.length == 1 ? candidates.first.first : nil
        end

        # Global (top-level) element declaration only. A ref particle
        # names a GLOBAL declaration; the index also holds inline ones,
        # and a qualified local namesake must never satisfy the
        # owner-namespace probe (particlesQ016: ref "foo" unprefixed vs
        # the qualified local foo inside the restricted type).
        #
        # @param local_name [String]
        # @param namespace_uri [String, nil]
        # @return [Lutaml::Xml::Schema::Xsd::Element, nil]
        def resolve_global(local_name, namespace_uri)
          return nil if local_name.nil? || local_name.empty?

          candidates = @elements[local_name]
          return nil if candidates.empty?

          exact = candidates.find do |_element, namespace, kind|
            kind == :top && namespace_matches?(namespace, namespace_uri)
          end
          exact&.first
        end

        # The head declaration of an element's substitution group, when
        # the group name resolves to a global declaration.
        #
        # @param element [Lutaml::Xml::Schema::Xsd::Element]
        # @return [Lutaml::Xml::Schema::Xsd::Element, nil]
        def substitution_head_for(element)
          ref = element.substitution_group.to_s.split(/\s+/).first
          return nil if ref.to_s.empty?

          local = ref.split(":").last
          candidates = @elements[local] || []
          entry = candidates.find do |_candidate, _namespace, kind|
            kind == :top
          end
          entry&.first
        end

        # The identity constraint definition a constraint `ref` names
        # (XSD 1.1 §3.11.2, constraint by reference — id040/id043's
        # appx carries `<xs:unique ref="s:unique-clause"/>`). Named
        # constraints are schema-scoped: the referenced definition may
        # be top-level OR live on another element declaration (the
        # suite's unique-clause is defined on the sibling chap
        # particle). Resolution is by local name across every indexed
        # declaration, preferring the referring document's namespace.
        #
        # @param local_name [String]
        # @param namespace_uri [String, nil] the referring document's
        #   target namespace
        # @return [Key, Unique, Keyref, nil]
        def resolve_identity_constraint(local_name, namespace_uri)
          return nil if local_name.to_s.empty?

          candidates = named_constraints[local_name]
          return nil if candidates.empty?

          matched = candidates.find do |_constraint, owner|
            namespace_matches?(target_namespace_for(owner), namespace_uri)
          end
          (matched || candidates.first).first
        end

        # Every NAMED identity constraint in the repository, keyed by
        # name, with its owning declaration (the owner's target
        # namespace decides reference matches).
        #
        # @return [Hash{String => Array(Array(constraint, owner))}]
        def named_constraints
          @named_constraints ||= begin
            index = Hash.new { |hash, key| hash[key] = [] }
            @elements.each_value do |entries|
              entries.each do |element, _namespace, _kind|
                IDENTITY_CONSTRAINT_KINDS.each do |kind|
                  Array(element.public_send(kind)).each do |constraint|
                    name = constraint.name.to_s
                    index[name] << [constraint, element] unless name.empty?
                  end
                end
              end
            end
            schemas.each do |document|
              IDENTITY_CONSTRAINT_KINDS.each do |kind|
                Array(document.public_send(kind)).each do |constraint|
                  name = constraint.name.to_s
                  index[name] << [constraint, document] unless name.empty?
                end
              end
            end
            index
          end
        end

        # The assessment dialect — wired by the job's plumbing (the
        # rule engine threads its own). Component-level conditional
        # inclusion (XSD 1.1 §4.2) evaluates against it.
        attr_writer :schema_version

        # @return [String]
        def schema_version
          @schema_version ||
            ValidationConfiguration::DEFAULT_SCHEMA_VERSION
        end

        # @return [Float]
        def version_number
          @version_number ||= schema_version.to_f
        end

        # XSD 1.1 §4.2 conditional inclusion at the COMPONENT level: a
        # declaration whose vc: condition fails against the assessment
        # version is INERT — it contributes nothing (vc011's
        # vc:typeUnavailable="xs:integer" names a type every conforming
        # processor has, so under 1.1 that attribute does not exist).
        #
        # @param component [#vc_min_version, ...]
        # @return [Boolean]
        def vc_included?(component)
          min = component.vc_min_version.to_s
          max = component.vc_max_version.to_s
          return false if min.match?(/\S/) && version_number < min.to_f
          return false if max.match?(/\S/) && version_number > max.to_f

          vc_names_satisfy?(component.vc_type_unavailable,
                            :unavailable_type?, all: false) &&
            vc_names_satisfy?(component.vc_type_available,
                              :available_type?, all: true) &&
            vc_names_satisfy?(component.vc_facet_unavailable,
                              :unavailable_facet?, all: false) &&
            vc_names_satisfy?(component.vc_facet_available,
                              :available_facet?, all: true)
        end

        # A version condition on a NAME LIST: the declaration survives
        # only if at least one listed type/facet has the required
        # availability (§4.2: typeUnavailable="A B" keeps the
        # declaration when ANY of A/B is unavailable). An empty
        # condition includes.
        #
        # The §4.2 quantifiers: the *Available forms require ALL named
        # items available; the *Unavailable forms require ANY named item
        # unavailable (vc012: typeAvailable with one unknown type
        # excludes; vc011: typeUnavailable naming an available type
        # excludes).
        #
        # @return [Boolean]
        def vc_names_satisfy?(condition, predicate, all:)
          list = condition.to_s.split(/\s+/).reject(&:empty?)
          return true if list.empty?

          verdicts = list.map { |entry| public_send(predicate, entry) }
          all ? verdicts.all? : verdicts.any?
        end

        # @return [Boolean]
        def unavailable_type?(qname)
          !available_type?(qname)
        end

        # Availability is STRICT: only the built-in types and types
        # the repository actually defines count — the lenient
        # resolution fallback (a failed reference returning the raw
        # name) must not make unknown types look available (vc012).
        #
        # @return [Boolean]
        def available_type?(qname)
          parts = qname.to_s.split(":")
          local = parts.last.to_s
          return false if local.empty?

          if parts.size == 2 &&
              ValueSpace::BUILTIN_PREFIXES.include?(parts.first.to_s)
            return true if ValueSpace::BUILTIN_ANCESTORS.key?(local)

            # xs:error exists only in the 1.1 datatype inventory
            # (vc014: available under 1.1, not under 1.0).
            return local == "error" && version_number >= 1.1
          end

          resolved = resolve_named_type(local)
          resolved.is_a?(Lutaml::Xml::Schema::Xsd::SimpleType) ||
            resolved.is_a?(Lutaml::Xml::Schema::Xsd::ComplexType)
        end

        # The facets this processor implements — the XSD facet set is
        # fully ours; only names outside it are unavailable.
        #
        # @return [Boolean]
        def available_facet?(name)
          local = name.to_s.split(":").last.to_s
          return version_number >= 1.1 if local == "assertion"

          AVAILABLE_FACETS.include?(local)
        end

        # @return [Boolean]
        def unavailable_facet?(name)
          !available_facet?(name)
        end

        # Named type for an element's `type="prefix:Name"` reference.
        # Same-local-name types across composed documents resolve by
        # the OWNING declaration's namespace (schA1: ct-A exists in
        # ns-a/ns-b/no-namespace; the reference binds its own).
        #
        # @param schema_element [Lutaml::Xml::Schema::Xsd::Element, nil]
        # @return [Object, nil]
        def resolve_type(schema_element)
          return nil unless schema_element

          reference = schema_element.type
          return nil if reference.nil? || reference.to_s.empty?

          resolve_named_type(reference.to_s.split(":").last,
                             target_namespace_for(schema_element))
        end

        # Resolve a derivation base reference. A redefine body's own
        # self-reference names the ORIGINAL target declaration (the
        # XSD 1.1 §4.2.2 self-base hook) rather than the body again.
        #
        # @param reference [String] the base attribute value
        # @param owner_type [Object, nil] the type whose derivation
        #   carries the reference
        # @return [Object, nil]
        def resolve_base_type(reference, owner_type = nil)
          local = reference.to_s.split(":").last
          return nil if local.nil? || local.empty?

          if owner_type &&
              @redefined_complex_bodies[local].equal?(owner_type) &&
              @redefined_complex_originals.key?(owner_type)
            return @redefined_complex_originals[owner_type]
          end

          resolve_named_type(local, target_namespace_for(owner_type))
        end

        # Whether a type is or derives from an xs:redefine complex-type
        # body (the effective type composed across the redefine target).
        #
        # @param type [Object]
        # @return [Boolean]
        def derives_from_redefined_type?(type, depth = 0, seen = nil)
          return false if type.nil? || depth > 10
          return false unless
            type.is_a?(Lutaml::Xml::Schema::Xsd::ComplexType)

          seen ||= {}.compare_by_identity
          return false if seen.key?(type)

          seen[type] = true
          return true if @redefined_complex_bodies.values.any? do |body|
            body.equal?(type)
          end

          content = type.complex_content
          return false unless content

          part = Array(content.extension).first ||
            Array(content.restriction).first
          return false unless part

          base = resolve_base_type(part.base.to_s, type)
          derives_from_redefined_type?(base, depth + 1, seen)
        end

        # Named complex or simple type by local name, preferring a
        # candidate declared in owner_ns.
        #
        # @param local_name [String]
        # @param owner_ns [String, nil] the referencing declaration's
        #   target namespace
        # @return [Object, nil]
        def resolve_named_type(local_name, owner_ns = nil)
          return nil if local_name.nil? || local_name.empty?

          # A redefine SIMPLE-type body is the effective type for every
          # reference to the name.
          body = @redefined_simple_bodies[local_name]
          return body if body

          # A redefine COMPLEX-type body is equally the effective type.
          body = @redefined_complex_bodies[local_name]
          return body if body

          list = named_type_candidates(local_name)
          return nil if list.empty?
          # A nil owner means the referencing declaration lives in NO
          # namespace (schA1_c): prefer the no-namespace candidate, not
          # just the first.
          if owner_ns.nil?
            return list.find { |t| @namespaces[t].to_s.empty? } ||
                list.first
          end

          list.find { |t| @namespaces[t] == owner_ns } || list.first
        end

        # Namespace-EXACT named type resolution: a QName reference
        # (xsi:type) names the type in its resolved namespace, never a
        # same-named type in another namespace.
        #
        # @param local_name [String]
        # @param namespace_uri [String, nil]
        # @return [Object, nil]
        def resolve_named_type_exact(local_name, namespace_uri)
          return nil if local_name.nil? || local_name.empty?

          wanted = namespace_uri.to_s
          body = @redefined_simple_bodies[local_name] ||
            @redefined_complex_bodies[local_name]
          if body && (@namespaces[body].to_s == wanted)
            return body
          end

          list = named_type_candidates(local_name)
          list.find { |type| @namespaces[type].to_s == wanted }
        end

        # Normalize a type reference to "xs:local" when its QName
        # resolves to the XML Schema namespace through the OWNER
        # schema document's namespace bindings (an unprefixed builtin
        # reference uses the schema document's default namespace).
        #
        # @param reference [String]
        # @param owner [Object, nil] declaration carrying the reference
        # @return [String, nil]
        def expanded_builtin_reference(reference, owner = nil)
          ref = reference.to_s.strip
          return nil if ref.empty?

          if ref.include?(":")
            prefix, local = ref.split(":", 2)
          else
            prefix = nil
            local = ref
          end
          return nil if local.to_s.empty?

          schema = owner && @owner_schemas[owner]
          declarations = schema&.xmlns_declarations
          namespace = if declarations.is_a?(Hash)
                        if prefix.nil?
                          declarations[nil].to_s
                        else
                          declarations[prefix].to_s
                        end
                      elsif prefix && %w[xs xsd].include?(prefix)
                        EngineContext::XSD_NAMESPACE
                      end
          return nil unless namespace == EngineContext::XSD_NAMESPACE

          "xs:#{local}"
        end

        # Every top-level and nested declaration of the name, in
        # document order: schemas first, then parsed redefine targets
        # (names a redefine body redefines stay off the targets).
        #
        # @return [Array<Object>]
        def named_type_candidates(local_name)
          cache = @named_type_lists ||= {}
          return cache[local_name] if cache.key?(local_name)

          list = []
          schemas.each do |schema|
            found = Array(schema.complex_type).find do |ct|
              ct.name == local_name
            end
            found ||= Array(schema.simple_type).find do |st|
              st.name == local_name
            end
            list << found if found

            nested = find_nested_named_types(local_name, schema)
            list.concat(nested)
          end
          unless @redefined_body_names.include?(local_name)
            @redefined_targets.each do |schema|
              found = Array(schema.complex_type).find do |ct|
                ct.name == local_name
              end
              found ||= Array(schema.simple_type).find do |st|
                st.name == local_name
              end
              list << found if found
            end
          end
          cache[local_name] = list.uniq
        end

        # EVERY same-named type across the whole nested include/import
        # tree, in document order. The single-match walk stopped at the
        # FIRST hit (schG1: ns-b's ct-A shadowed ns-c's two imports
        # deep, so the owner-ns preference missed and ns-a's type won
        # for the ns-c element — a same-local-name swap).
        #
        # @return [Array<Object>]
        # The child documents a schema reaches: resolved xs:include
        # and xs:import targets, plus the COMPOSED VIEWS of its
        # xs:override entries (XSD 1.1 §4.2.4 — the view replaces the
        # referenced document for every reference made from here).
        #
        # @param schema [Lutaml::Xml::Schema::Xsd::Schema]
        # @return [Array<Lutaml::Xml::Schema::Xsd::Schema>]
        def nested_documents(schema)
          documents = Array(schema.include) + Array(schema.import)
          Array(schema.override).each do |entry|
            next unless entry.is_a?(Lutaml::Xml::Schema::Xsd::Override)

            view = entry.composed
            documents << view if view.is_a?(Lutaml::Xml::Schema::Xsd::Schema)
          end
          documents.select do |doc|
            doc.is_a?(Lutaml::Xml::Schema::Xsd::Schema)
          end.reject { |doc| held_schema_signature?(doc) }
        end

        # Whether a schema document is already held by the repository
        # top-level (a nested include/import copy of a held document is
        # an unindexed duplicate; its declarations come from the held
        # top-level schema).
        #
        # @return [Boolean]
        def held_schema_signature?(schema)
          held = @held_document_signatures ||= schemas.filter_map do |doc|
            schema_signature(doc)
          rescue StandardError
            nil
          end
          held.include?(schema_signature(schema))
        end

        def find_nested_named_types(local_name, schema, depth = 0)
          return [] if depth > 8

          nested_documents(schema).flat_map do |nested|
            next [] unless nested.is_a?(Lutaml::Xml::Schema::Xsd::Schema)

            found = Array(nested.complex_type).find do |ct|
              ct.name == local_name
            end
            found ||= Array(nested.simple_type).find do |st|
              st.name == local_name
            end
            [found, *find_nested_named_types(local_name, nested, depth + 1)]
              .compact
          end
        end

        # Builtin numeric types: values compare in the numeric value
        # space (3.0 == 3), unlike strings.
        NUMERIC_BUILTINS = %w[
          decimal float double integer long int short byte
          nonPositiveInteger negativeInteger nonNegativeInteger
          positiveInteger unsignedLong unsignedInt unsignedShort
          unsignedByte precisionDecimal
        ].freeze

        # The primitive value-space family a named simple type belongs
        # to: :decimal covers decimal and its integer derivatives (one
        # overlapping space, decimal 1 == integer 1), :float covers
        # float/double (a DISJOINT primitive — float 1 is not decimal 1),
        # :boolean its own. Derived named types resolve through
        # restriction base chains.
        #
        # @param local_name [String]
        # @param depth [Integer] recursion guard
        # @return [Symbol, nil]
        # The builtin simple-type names a type spec or inline type
        # derives from: restriction base chains, list item types and
        # union member types — named types resolved across documents,
        # inline list/union members descended. The ID/IDREF family
        # reaches through every one of those forms (s3_3_4: a
        # restriction of xs:ID, listOfIDs, unions containing xs:ID,
        # simpleContent extensions over them).
        #
        # @param spec_or_type [String, SimpleType, nil] a type attribute
        #   value ("xs:ID", "listOfIDs") or an inline simple type
        # @return [Array<String>] builtin leaf local names
        def builtin_leaf_names(spec_or_type)
          builtin_leaf_specs(spec_or_type).uniq
        end

        # The builtin leaves IN DERIVATION ORDER, duplicates kept —
        # union member order decides which member a value belongs to
        # (XSD 1.0 §2.5.2: the first matching memberType), so ID/IDREF
        # collection over union-derived types needs the order.
        #
        # @param spec_or_type [String, SimpleType, nil]
        # @return [Array<String>]
        def builtin_leaf_specs(spec_or_type)
          leaves = []
          collect_builtin_leaves(spec_or_type, leaves, 0)
          leaves
        end

        # The builtin leaves WITH the contributing member's own
        # constraining PATTERNS, in derivation order: [leaf, patterns].
        # Union-token classification must honor a member's pattern
        # facet, not only its base lexical — a member restricting
        # xs:IDREF with pattern "A.*" claims only A-prefixed tokens,
        # so "B001" in that union belongs to the NEXT member (id007's
        # mixed ID/IDREF lists).
        #
        # @param spec_or_type [String, SimpleType, nil]
        # @return [Array(Array(String, Array<String>))] [leaf, patterns]
        def builtin_member_guards(spec_or_type)
          guards = []
          collect_member_guards(spec_or_type, guards, 0, [])
          guards
        end

        # @return [void]
        def collect_member_guards(spec_or_type, guards, depth, patterns)
          return if depth > 10

          named = case spec_or_type
                  when Lutaml::Xml::Schema::Xsd::SimpleType
                    spec_or_type
                  else
                    local = spec_or_type.to_s.split(":").last.to_s
                    return if local.empty?

                    resolve_named_type(local)
                  end
          if named.is_a?(Lutaml::Xml::Schema::Xsd::SimpleType)
            # Patterns accumulate down a restriction chain: a member's
            # own pattern AND its bases' all apply to its tokens.
            own = patterns +
              Array(named.restriction&.pattern).filter_map(&:value)
            if named.restriction
              collect_member_guards(named.restriction.base, guards,
                                    depth + 1, own)
            end
            if named.list
              collect_member_guards(named.list.item_type, guards,
                                    depth + 1, [])
              collect_member_guards(named.list.simple_type, guards,
                                    depth + 1, [])
            end
            union = named.union
            if union
              union.member_types.to_s.split(/\s+/).each do |member|
                collect_member_guards(member, guards, depth + 1, [])
              end
              Array(union.simple_type).each do |inline|
                collect_member_guards(inline, guards, depth + 1, [])
              end
            end
            return
          end

          local = spec_or_type.to_s.split(":").last.to_s
          guards << [local, patterns] unless local.empty?
        end

        def value_space_family(local_name, depth = 0)
          return nil if depth > 10

          family = if %w[float double].include?(local_name.to_s)
                     :float
                   elsif local_name.to_s == "boolean"
                     :boolean
                   elsif %w[duration yearMonthDuration dayTimeDuration].include?(local_name.to_s)
                     :duration
                   elsif %w[date dateTime time gYear gYearMonth gMonth
                            gMonthDay gDay].include?(local_name.to_s)
                     :temporal
                   elsif NUMERIC_BUILTINS.include?(local_name.to_s)
                     :decimal
                   end
          return family if family

          named = resolve_named_type(local_name)
          return nil unless named.is_a?(Lutaml::Xml::Schema::Xsd::SimpleType)
          return nil unless named.restriction

          value_space_family(
            named.restriction.base.to_s.split(":").last, depth + 1
          )
        end

        # @return [void]
        def collect_builtin_leaves(spec_or_type, leaves, depth)
          return if depth > 10

          named = case spec_or_type
                  when Lutaml::Xml::Schema::Xsd::SimpleType
                    spec_or_type
                  else
                    local = spec_or_type.to_s.split(":").last.to_s
                    return if local.empty?

                    resolve_named_type(local)
                  end
          if named.is_a?(Lutaml::Xml::Schema::Xsd::SimpleType)
            if named.restriction
              collect_builtin_leaves(named.restriction.base, leaves,
                                     depth + 1)
            end
            if named.list
              collect_builtin_leaves(named.list.item_type, leaves,
                                     depth + 1)
              collect_builtin_leaves(named.list.simple_type, leaves,
                                     depth + 1)
            end
            union = named.union
            if union
              union.member_types.to_s.split(/\s+/).each do |member|
                collect_builtin_leaves(member, leaves, depth + 1)
              end
              Array(union.simple_type).each do |inline|
                collect_builtin_leaves(inline, leaves, depth + 1)
              end
            end
            return
          end

          local = spec_or_type.to_s.split(":").last.to_s
          leaves << local unless local.empty?
        end

        # The declared type local name of an attribute on a complex
        # type: its own attribute list, then the derivation base chain
        # (attributes flow through extension and restriction).
        #
        # @param type [Lutaml::Xml::Schema::Xsd::ComplexType]
        # @param attr_local [String]
        # @param depth [Integer] recursion guard
        # @return [String, nil]
        def declared_attribute_type(type, attr_local, depth = 0)
          return nil if depth > 6
          return nil unless type.is_a?(Lutaml::Xml::Schema::Xsd::ComplexType)

          Array(type.attribute).each do |attr|
            next unless attr.name == attr_local

            return attr.type.to_s.split(":").last if attr.type

            ref_local = attr.ref.to_s.split(":").last
            ref_global = ref_local && resolve_attribute(ref_local, nil)
            return ref_global&.type.to_s.split(":").last if ref_global
          end

          content = type.complex_content || type.simple_content
          return nil unless content

          part = Array(content.extension).first ||
            Array(content.restriction).first
          return nil unless part

          Array(part.attribute).each do |attr|
            next unless attr.name == attr_local

            return attr.type.to_s.split(":").last if attr.type
          end

          declared_attribute_type(
            resolve_named_type(part.base.to_s.split(":").last),
            attr_local, depth + 1
          )
        end

        # The Attribute MODEL declared for attr_local on a complex type:
        # its own attribute list (refs resolve to the global
        # declaration), then the derivation base chain through extension
        # and restriction.
        #
        # @param type [Lutaml::Xml::Schema::Xsd::ComplexType]
        # @param attr_local [String]
        # @param depth [Integer] recursion guard
        # @return [Lutaml::Xml::Schema::Xsd::Attribute, nil]
        def find_declared_attribute(type, attr_local, depth = 0)
          return nil if depth > 6
          return nil unless type.is_a?(Lutaml::Xml::Schema::Xsd::ComplexType)

          Array(type.attribute).each do |attr|
            next unless attr.name == attr_local

            return attr if attr.type

            ref_local = attr.ref.to_s.split(":").last
            ref_global = ref_local && resolve_attribute(ref_local, nil)
            return ref_global if ref_global
          end

          content = type.complex_content || type.simple_content
          return nil unless content

          part = Array(content.extension).first ||
            Array(content.restriction).first
          return nil unless part

          Array(part.attribute).each do |attr|
            next unless attr.name == attr_local

            return attr if attr.type

            ref_local = attr.ref.to_s.split(":").last
            ref_global = ref_local && resolve_attribute(ref_local, nil)
            return ref_global if ref_global
          end

          find_declared_attribute(
            resolve_named_type(part.base.to_s.split(":").last),
            attr_local, depth + 1
          )
        end

        # The value an attribute declaration SUPPLIES when the instance
        # omits it: fixed, else default (XSD 1.0 §3.2.3 — idF016/017).
        #
        # @param type [Lutaml::Xml::Schema::Xsd::ComplexType]
        # @param attr_local [String]
        # @return [String, nil]
        def declared_attribute_supply(type, attr_local)
          declaration = find_declared_attribute(type, attr_local)
          return nil unless declaration

          supplied = [declaration.fixed, declaration.default].compact
            .find { |value| value.to_s.match?(/\S/) }
          supplied&.to_s
        end

        # Global attribute declaration by name (for strict xs:anyAttribute
        # checks).
        #
        # @param name [String] local attribute name
        # @param namespace_uri [String, nil] instance attribute namespace
        # @return [Lutaml::Xml::Schema::Xsd::Attribute, nil]
        def resolve_attribute(name, namespace_uri)
          return nil if name.nil? || name.empty?

          # The xml namespace built-ins are declared by the spec, not by
          # any schema document.
          return XmlBuiltins.attribute(name) if
            namespace_uri == XmlBuiltins::NAMESPACE

          candidates = @attributes[name]
          return nil if candidates.empty?

          exact = candidates.find do |_attribute, namespace|
            namespace_matches?(namespace, namespace_uri)
          end
          return exact&.first if exact

          return nil unless namespace_uri.to_s.empty?

          candidates.length == 1 ? candidates.first.first : nil
        end

        # Named group declaration by local name (for xs:group reference
        # expansion in the content and occurrence walks). Group refs
        # reach across imports (groupB009: an extension body references
        # a group declared in the imported document), so nested
        # resolved schemas are searched too.
        #
        # @param local_name [String]
        # @return [Lutaml::Xml::Schema::Xsd::Group, nil]
        def resolve_group(local_name)
          return nil if local_name.nil? || local_name.empty?

          # A redefine body is the effective definition for every
          # reference to the name — the target originals never serve.
          body = @redefined_groups[local_name]
          return body if body

          schemas.each do |schema|
            found = Array(schema.group).find { |g| g.name == local_name }
            return found if found

            found = find_nested_group(local_name, schema)
            return found if found
          end
          @redefined_targets.each do |schema|
            found = Array(schema.group).find { |g| g.name == local_name }
            return found if found
          end
          nil
        end

        # Resolve a group REF particle: a self-reference inside a
        # redefine body names the ORIGINAL target group (XSD 1.0
        # §4.2.2); every other ref resolves the effective group.
        #
        # @param group [Lutaml::Xml::Schema::Xsd::Group]
        # @return [Object, nil]
        def resolve_group_reference(group)
          return nil unless group

          original = @redefined_group_self_refs[group]
          return original if original

          local = (group.ref || group.name).to_s.split(":").last
          resolve_group(local)
        end

        # @return [Object, nil]
        def find_nested_group(local_name, schema, depth = 0)
          return nil if depth > 8

          nested_documents(schema).each do |nested|
            next unless nested.is_a?(Lutaml::Xml::Schema::Xsd::Schema)

            found = Array(nested.group).find { |g| g.name == local_name }
            return found if found

            found = find_nested_group(local_name, nested, depth + 1)
            return found if found
          end
          nil
        end

        # Content-model particle of the element's type, for occurrence
        # and content-model rules.
        #
        # @param schema_element [Lutaml::Xml::Schema::Xsd::Element]
        # @return [Object, nil]
        def content_model_for(schema_element)
          type = if schema_element.is_a?(Lutaml::Xml::Schema::Xsd::ComplexType)
                   # An override-dispatched ComplexType IS the type
                   # (addB188's assessed root).
                   schema_element
                 elsif schema_element.is_a?(Lutaml::Xml::Schema::Xsd::Element)
                   schema_element.complex_type || resolve_type(schema_element)
                 end
          particle_for_type(type)
        end

        # Content-model particle of a NAMED type (for xsi:type overrides).
        #
        # @param local_name [String]
        # @return [Object, nil]
        def content_model_for_named(local_name)
          particle_for_type(resolve_named_type(local_name))
        end

        # Whether the element declaration an identity-constraint field
        # binds to is SIMPLE-typed. A field may take an identity value
        # only from a simple-typed node: a complex type with complex
        # content (element children, idK012) or xsd:anyType — the
        # default for a typeless local declaration (idZ010's A3/A22) —
        # supplies no identity value. The declaration is reached by
        # descending the IC owner's content model through the raw
        # selector path, then the selector element's own type through
        # the raw field path.
        #
        # @param owner_type [Lutaml::Xml::Schema::Xsd::ComplexType, nil]
        # @param selector_raw [String] the selector XPath as written
        # @param field_raw [String] the field XPath as written
        # @return [Boolean, nil] nil when unresolvable (no determination)
        def field_declaration_simple(owner_type, selector_raw, field_raw)
          sel_type = path_bound_type(owner_type, selector_raw)
          bound = sel_type && path_bound_with_decl(sel_type, field_raw)
          return unless bound

          field_type, field_decl, owner_self = bound
          return type_supplies_identity_value?(field_type) if owner_self
          return unless field_decl

          element_declaration_simple?(field_decl)
        end

        # The ordered same-named inline particles of the parent's
        # content model — the CHILD→PARTICLE binding. The parent model
        # binds every named child (schA1/D10: same local names across
        # namespaces resolve through the OWNING parent's type, not the
        # name+namespace guess; isDefault079: duplicate regvalueop
        # locals bind positionally). Returns [] unless EVERY particle
        # is indexed (attempt-3's starvation: raw particles carry none
        # of the form/ns metadata the rules assume). The walk keeps its
        # own cycle guard — the resolver's each_particle_element
        # memoizes visited nodes on the instance and would poison
        # repeated walks.
        #
        # @param parent_declaration [Lutaml::Xml::Schema::Xsd::Element, nil]
        # @param local_name [String]
        # @return [Array<Lutaml::Xml::Schema::Xsd::Element>]
        #
        # Memoized per (declaration, local name): the dispatch calls
        # this for every element, and the particle-tree walk cost is
        # constant across elements of the same parent type (the schema
        # is immutable once indexed).
        def positional_children(parent_declaration, local_name)
          key = [parent_declaration.object_id, local_name]
          cache = (@positional_children ||= {})
          cached = cache[key]
          return cached if cached

          type = parent_declaration&.complex_type ||
            resolve_type(parent_declaration)
          computed = []
          if type.is_a?(Lutaml::Xml::Schema::Xsd::ComplexType)
            particles = []
            collect_named_particles(particle_for_type(type), local_name,
                                    particles, {}.compare_by_identity, 0)
            computed = particles if particles.all? { |p| @namespaces.key?(p) }
          end
          cache[key] = computed
          computed
        end

        private

        # The effective type model of an element declaration: inline
        # complex/simple type, else the named type reference.
        #
        # @return [Object, nil]
        def declaration_type(declaration)
          return declaration.complex_type if declaration.complex_type
          return declaration.simple_type if declaration.simple_type

          reference = declaration.type.to_s
          return nil if reference.empty?

          resolve_named_type(
            reference.split(":").last,
            target_namespace_for(declaration),
          )
        end

        # Collect the assertion facets of a type and its derivation
        # chain.
        #
        # @return [void]
        def collect_assertions(type, result, seen, depth)
          return if type.nil? || depth > 8 || seen.key?(type)
          return if type.is_a?(String)

          seen[type] = true
          case type
          when Lutaml::Xml::Schema::Xsd::ComplexType
            collect_complex_assertions(type, result, seen, depth)
          when Lutaml::Xml::Schema::Xsd::SimpleType
            collect_simple_type_assertions(type, result, seen, depth)
          when Lutaml::Xml::Schema::Xsd::RestrictionSimpleType
            append_assertions(result, type.assertion, simple_facet: true)
            collect_simple_assertion_base(type, result, seen, depth)
          when Lutaml::Xml::Schema::Xsd::ExtensionSimpleContent,
               Lutaml::Xml::Schema::Xsd::RestrictionSimpleContent,
               Lutaml::Xml::Schema::Xsd::ExtensionComplexContent,
               Lutaml::Xml::Schema::Xsd::RestrictionComplexContent
            append_assertions(result, type.assert, simple_facet: false)
            collect_part_base(type.base, nil, result, seen, depth)
          end
        end

        def append_assertions(result, assertions, simple_facet:)
          Array(assertions).each do |assertion|
            result << AssertionEntry.new(
              assertion: assertion,
              simple_facet: simple_facet,
            )
          end
        end

        # @return [void]
        def collect_simple_type_assertions(type, result, seen, depth)
          collect_assertions(type.restriction, result, seen, depth + 1)
          collect_list_assertions(type.list, result, seen, depth) if type.list
          if type.union
            collect_union_assertions(type.union, result, seen, depth)
          end
        end

        # @return [void]
        def collect_list_assertions(list, result, seen, depth)
          collect_assertions(list.simple_type, result, seen, depth + 1)
          collect_assertions(
            resolve_assertion_reference(list.item_type), result, seen, depth + 1
          )
        end

        # @return [void]
        def collect_union_assertions(union, result, seen, depth)
          collect_assertions(union.simple_type, result, seen, depth + 1)
          union.member_types.to_s.split(/\s+/).each do |reference|
            collect_assertions(
              resolve_assertion_reference(reference), result, seen, depth + 1
            )
          end
        end

        # @return [Object, nil]
        def resolve_assertion_reference(reference)
          text = reference.to_s.strip
          return nil if text.empty?

          resolve_named_type(text.split(":").last)
        end

        # @return [void]
        def collect_complex_assertions(type, result, seen, depth)
          append_assertions(result, type.assert, simple_facet: false)
          Array(type.attribute).each do |attr|
            collect_attribute_assertions(attr, result, seen, depth)
          end
          content = type.complex_content || type.simple_content
          return unless content

          parts = Array(content.extension) + Array(content.restriction)
          parts.each do |part|
            append_assertions(result, part.assert, simple_facet: false)
            Array(part.attribute).each do |attr|
              collect_attribute_assertions(attr, result, seen, depth)
            end
            collect_part_base(part.base, type, result, seen, depth)
          end
        end

        # @return [void]
        def collect_attribute_assertions(attr, result, seen, depth)
          return unless attr

          reference = attr.ref.to_s
          if attr.name.to_s.empty? && reference.match?(/\S/)
            global = resolve_attribute(reference.split(":").last, nil)
            return unless global && !global.equal?(attr)

            attr = global
          end
          if attr.simple_type
            collect_assertions(attr.simple_type, result, seen, depth + 1)
          elsif attr.type.to_s.match?(/\S/)
            collect_assertions(
              resolve_named_type(attr.type.to_s.split(":").last),
              result, seen, depth + 1
            )
          end
        end

        # @return [void]
        def collect_simple_assertion_base(type, result, seen, depth)
          reference = type.base.to_s
          return unless reference.match?(/\S/)

          base = resolve_base_type(reference, nil) ||
            resolve_named_type(reference.split(":").last)
          collect_assertions(base, result, seen, depth + 1)
        end

        # @return [void]
        def collect_part_base(reference, owner, result, seen, depth)
          reference = reference.to_s
          return unless reference.match?(/\S/)

          base = owner && resolve_base_type(reference, owner)
          base ||= resolve_named_type(reference.split(":").last)
          collect_assertions(base, result, seen, depth + 1)
        end

        # Depth-first ordered collection of same-named element
        # particles; per-call visited set (identity-keyed), group refs
        # expanded.
        #
        # @return [void]
        def collect_named_particles(node, local_name, out, visited, depth)
          return if node.nil? || depth > 24

          if node.is_a?(Array)
            node.each do |child|
              collect_named_particles(child, local_name, out, visited,
                                      depth + 1)
            end
            return
          end
          return if visited[node]

          visited[node] = true

          if node.is_a?(Lutaml::Xml::Schema::Xsd::Element)
            if node.name.to_s.split(":").last == local_name
              out << node
            elsif node.ref.to_s.match?(/\S/) &&
                node.ref.to_s.split(":").last == local_name
              global = resolve_global(node.ref.to_s.split(":").last, nil)
              out << global if global
            end
            return
          end

          nested = CONTAINER_NESTED_KINDS[node.class]
          nested&.each do |kind|
            collect_named_particles(Array(node.public_send(kind)),
                                    local_name, out, visited, depth + 1)
          end
          (CONTAINER_LEAF_KINDS[node.class] || []).each do |kind|
            Array(node.public_send(kind)).each do |leaf|
              next unless leaf

              if leaf.is_a?(Lutaml::Xml::Schema::Xsd::Group)
                resolved = if leaf.ref
                             resolve_group(leaf.ref.to_s
                                             .split(":").last)
                           else
                             leaf
                           end
                collect_named_particles(resolved, local_name, out, visited,
                                        depth + 1)
              elsif leaf.is_a?(Lutaml::Xml::Schema::Xsd::Element)
                collect_named_particles(leaf, local_name, out, visited,
                                        depth + 1)
              end
            end
          end
        end

        # Whether a TYPE carries an identity value for a field bound to
        # the selector node itself (a "." field): a simple type or a
        # complex type with simple content does; complex content does not.
        #
        # @param type [Object]
        # @return [Boolean, nil]
        def type_supplies_identity_value?(type)
          case type
          when Lutaml::Xml::Schema::Xsd::SimpleType then true
          when Lutaml::Xml::Schema::Xsd::ComplexType
            !type.simple_content.nil?
          end
        end

        # The type an identity-constraint XPath (selector or field)
        # binds to, descended through the content model from +type+.
        # A bare "." binds +type+ itself; each named step locates the
        # child element declaration and descends into its type.
        #
        # @param type [Object, nil]
        # @param raw_path [String] the XPath as written
        # @return [Object, nil]
        def path_bound_type(type, raw_path, depth = 0)
          path_bound_with_decl(type, raw_path, depth)&.first
        end

        # The bound type AND the final element declaration of an
        # identity-constraint XPath. The declaration is nil when the
        # path is a bare "." (the bound node IS the starting element).
        #
        # @param type [Object, nil]
        # @param raw_path [String] the XPath as written
        # @return [Array(Object, Object, Boolean), nil] [type, decl,
        #   owner_self] — nil when unresolvable
        def path_bound_with_decl(type, raw_path, depth = 0)
          return nil if type.nil? || depth > 8

          steps = raw_path.to_s.split("/").reject do |step|
            step.empty? || step == "."
          end
          current = type
          decl = nil
          steps.each_with_index do |step, index|
            local = step.split(":").last
            return nil if step.start_with?("@") || local.nil? || local == "*"

            decl = declared_child_element(current, local, depth)
            return nil unless decl

            current = declared_element_type(decl, depth)
            # A nil type mid-path (typeless or unresolvable named)
            # cannot descend further; a nil type on the FINAL step
            # still binds its declaration — typeless defaults to
            # xsd:anyType, which the caller's predicate decides.
            return nil if current.nil? && index < steps.length - 1
          end
          [current, decl, steps.empty?]
        end

        # The element declaration for +local_name+ in the content model
        # of +type+: its own particles first, then the derivation base
        # chain (derived types inherit the base's particles).
        #
        # @param type [Object, nil]
        # @param local_name [String]
        # @param depth [Integer] recursion guard
        # @return [Lutaml::Xml::Schema::Xsd::Element, nil]
        def declared_child_element(type, local_name, depth = 0)
          return nil if depth > 8
          return nil unless type.is_a?(Lutaml::Xml::Schema::Xsd::ComplexType)

          found = find_particle_element(particle_for_type(type), local_name,
                                        depth)
          return found if found

          content = type.complex_content
          part = content && (Array(content.extension).first ||
            Array(content.restriction).first)
          return nil unless part

          declared_child_element(
            resolve_named_type(part.base.to_s.split(":").last),
            local_name, depth + 1
          )
        end

        # Depth-first search for an Element particle named +local_name+.
        # A ref particle binds the GLOBAL declaration (the descent needs
        # its type); prefix-insensitive, the same trade the adapted
        # XPath evaluation makes.
        #
        # @param node [Object, Array, nil]
        # @param local_name [String]
        # @param depth [Integer] recursion guard
        # @return [Lutaml::Xml::Schema::Xsd::Element, nil]
        def find_particle_element(node, local_name, depth = 0)
          return nil if node.nil? || depth > 24

          if node.is_a?(Array)
            node.each do |child|
              found = find_particle_element(child, local_name, depth + 1)
              return found if found
            end
            return nil
          end

          if node.is_a?(Lutaml::Xml::Schema::Xsd::Element)
            return node if node.name.to_s.split(":").last == local_name

            ref_local = node.ref.to_s.split(":").last
            return nil unless ref_local == local_name

            return resolve_global(ref_local, nil)
          end

          nested = CONTAINER_NESTED_KINDS[node.class]
          nested&.each do |kind|
            found = find_particle_element(Array(node.public_send(kind)),
                                          local_name, depth + 1)
            return found if found
          end
          (CONTAINER_LEAF_KINDS[node.class] || []).each do |kind|
            Array(node.public_send(kind)).each do |leaf|
              next unless leaf

              if leaf.is_a?(Lutaml::Xml::Schema::Xsd::Group)
                resolved = if leaf.ref
                             resolve_group(leaf.ref.to_s
                                             .split(":").last)
                           else
                             leaf
                           end
                found = find_particle_element(resolved, local_name,
                                              depth + 1)
                return found if found
              elsif leaf.is_a?(Lutaml::Xml::Schema::Xsd::Element)
                found = find_particle_element(leaf, local_name, depth + 1)
                return found if found
              end
            end
          end
          nil
        end

        # The TYPE a bound element declaration carries: its inline
        # complexType or simpleType, else the named type its +type+
        # attribute resolves to.
        #
        # @param element_decl [Lutaml::Xml::Schema::Xsd::Element]
        # @param depth [Integer] recursion guard
        # @return [Object, nil]
        def declared_element_type(element_decl, _depth = 0)
          return element_decl.complex_type if element_decl.complex_type
          return element_decl.simple_type if element_decl.simple_type

          name = element_decl.type.to_s
          return nil if name.empty?

          resolve_named_type(name.split(":").last)
        end

        # Whether a bound element declaration's type is SIMPLE: an
        # inline simpleType, a simple-named type, or a complex type
        # with SIMPLE content (text value carries the identity value).
        # Complex content — including xsd:anyType, the default for a
        # typeless declaration — is NOT simple.
        #
        # @param element_decl [Lutaml::Xml::Schema::Xsd::Element]
        # @return [Boolean, nil] nil when the named type is unresolvable
        def element_declaration_simple?(element_decl)
          return true if element_decl.simple_type

          complex = element_decl.complex_type
          return !complex.simple_content.nil? if complex

          name = element_decl.type.to_s
          return false if name.empty?

          parts = name.split(":")
          return false if parts.last == "anyType"

          resolved = resolve_named_type(parts.last)
          case resolved
          when Lutaml::Xml::Schema::Xsd::SimpleType then true
          when Lutaml::Xml::Schema::Xsd::ComplexType
            !resolved.simple_content.nil?
          else
            # Unresolvable but builtin-prefixed (xs:/xsd: both bind the
            # schema namespace) is simple; unresolvable otherwise allows
            # no determination.
            parts.first.to_s.match?(/\Axs(d)?\z/) || nil
          end
        end

        def particle_for_type(type)
          case type
          when Lutaml::Xml::Schema::Xsd::ComplexType
            direct = Array(type.sequence).first ||
              Array(type.choice).first || Array(type.all).first ||
              Array(type.group).first
            return direct if direct

            # Derived types keep their particles under complex_content.
            if type.complex_content
              content = type.complex_content
              part = Array(content.extension).first ||
                Array(content.restriction).first
              return particle_for_type(part) if part
            end

            nil
          when Lutaml::Xml::Schema::Xsd::ExtensionComplexContent,
               Lutaml::Xml::Schema::Xsd::RestrictionComplexContent
            # A derivation body may be a bare group reference — the
            # ref's own minOccurs/maxOccurs govern the expanded model
            # (groupG/groupH class).
            Array(type.sequence).first ||
              Array(type.choice).first || Array(type.all).first ||
              Array(type.group).first
          end
        end

        def namespace_matches?(schema_namespace, instance_namespace)
          schema_namespace.to_s.empty? == instance_namespace.to_s.empty? &&
            schema_namespace.to_s == instance_namespace.to_s
        end

        def index_elements
          index = Hash.new { |hash, key| hash[key] = [] }
          # Schemas the repository holds directly must not be re-indexed
          # through another schema's resolved import. Different documents
          # can share a target namespace (schC3's no-namespace include
          # set), so the duplicate key is the serialized document, not
          # the namespace.
          held_signatures = schemas.filter_map do |schema|
            schema_signature(schema)
          rescue StandardError
            nil
          end
          schemas.each do |schema|
            index_schema(index, schema, held_signatures)
          rescue StandardError
            # Repositories can carry unparsable entries (broken packages);
            # they contribute no declarations.
            next
          end
          index_prohibited_attributes(schemas)
          # Prefer top-level declarations over inline ones.
          index.each_value do |candidates|
            candidates.sort_by! { |_element, _ns, kind| kind == :top ? 0 : 1 }
          end
          index
        end

        # Every attribute local name declared use="prohibited" anywhere
        # in the package (global attributes, attributeGroup definitions
        # and refs, complexType attribute lists and their content
        # parts).
        #
        # @return [void]
        def index_prohibited_attributes(schemas)
          @prohibited_attributes = {}
          schemas.each do |schema|
            next unless schema.is_a?(Lutaml::Xml::Schema::Xsd::Schema)

            Array(schema.attribute).each do |attribute|
              next unless prohibited_use?(attribute)

              @prohibited_attributes[attribute.name.to_s] = true
            end
            Array(schema.attribute_group).each do |group|
              Array(group.attribute).each do |attribute|
                next unless prohibited_use?(attribute)

                @prohibited_attributes[attribute.name.to_s] = true
              end
            end
            Array(schema.complex_type).each do |complex_type|
              index_prohibited_in_type(complex_type)
            end
            Array(schema.element).each do |element|
              index_prohibited_in_type(element.complex_type) if
                element.complex_type
            end
          end
        end

        # @return [void]
        def index_prohibited_in_type(complex_type)
          return unless complex_type

          Array(complex_type.attribute).each do |attribute|
            next unless prohibited_use?(attribute)

            @prohibited_attributes[attribute.name.to_s] = true
          end
          CONTENT_KINDS.each do |content_kind|
            content = complex_type.public_send(content_kind)
            next unless content

            CONTENT_PART_KINDS.each do |part_kind|
              part = content.public_send(part_kind)
              next unless part

              Array(part.attribute).each do |attribute|
                next unless prohibited_use?(attribute)

                @prohibited_attributes[attribute.name.to_s] = true
              end
            end
          end
        end

        # @return [Boolean]
        def prohibited_use?(attribute)
          attribute.use.to_s == "prohibited" &&
            attribute.name.to_s.match?(/\S/)
        end

        # Document signature for duplicate detection; memoized per
        # object (equal-valued models eql? together).
        #
        # @return [Array(String, String)]
        def schema_signature(schema)
          @signatures ||= {}.compare_by_identity
          @signatures[schema] ||= [schema.target_namespace.to_s,
                                   schema.to_xml]
        end

        # Exact namespaces for every PREFIXED ref particle in the
        # document, resolved through the document's own xmlns
        # declarations (lutaml-model 0.8.167+ retains them — #1131).
        # The prefix IS the semantics: a ref names the declaration its
        # prefix binds. Documents parsed by older lutaml-models carry
        # no declarations and simply contribute nothing.
        #
        # @return [void]
        def register_ref_namespaces(schema)
          declarations = schema.respond_to?(:xmlns_declarations) &&
            schema.xmlns_declarations
          return unless declarations.is_a?(Hash)

          descend = lambda do |node, depth|
            return if depth > 10
            return unless node

            if node.is_a?(Array)
              node.each { |child| descend.call(child, depth) }
              return
            end

            if node.is_a?(Lutaml::Xml::Schema::Xsd::Element)
              ref = node.ref.to_s
              if ref.include?(":")
                uri = declarations[ref.split(":").first]
                @ref_namespaces[node] = uri if uri
              end
              # An element's INLINE type carries the wildcards and refs
              # its document owns — record their owner too (wildcards
              # under a global element's anonymous complexType resolve
              # their notQName prefixes there).
              descend.call(node.complex_type, depth + 1) if
                node.complex_type
              return
            end
            if node.is_a?(Lutaml::Xml::Schema::Xsd::Any) ||
                node.is_a?(Lutaml::Xml::Schema::Xsd::AnyAttribute)
              # The document a wildcard is declared in: notQName's
              # prefixed items and ##targetNamespace resolve against
              # its own document's bindings.
              @wildcard_owner_schemas[node] = schema
              return
            end
            if node.is_a?(Lutaml::Xml::Schema::Xsd::Group)
              declaration =
                resolve_group((node.ref || node.name).to_s.split(":").last)
              container = declaration &&
                (Array(declaration.sequence).first ||
                 Array(declaration.choice).first ||
                 Array(declaration.all).first)
              descend.call(container, depth + 1) if container
              return
            end

            containers = DESCEND_CONTAINER_ACCESSORS[node.class]
            return unless containers

            containers.each do |accessor|
              Array(node.public_send(accessor)).each do |child|
                descend.call(child, depth + 1)
              end
            end
          end
          descend.call(schema, 0)
        end

        public

        # The complex type a declaration presents: itself when already a
        # complex type, otherwise its inline or referenced type. The
        # wildcard namespace tokens (##targetNamespace, notNamespace)
        # resolve against the OWNING TYPE's document, not the element
        # that references the type (wild053: the type in the imported
        # document, not the importing one).
        #
        # @param schema_element [Object, nil]
        # @return [Lutaml::Xml::Schema::Xsd::ComplexType, nil]
        def type_of(schema_element)
          return nil unless schema_element

          if schema_element.is_a?(Lutaml::Xml::Schema::Xsd::ComplexType)
            schema_element
          else
            schema_element.complex_type || resolve_type(schema_element)
          end
        end

        # The namespace a PREFIXED notQName item names, through the
        # wildcard's own document's xmlns bindings; nil when the
        # wildcard (or its bindings) is unknown or the prefix unbound.
        #
        # @param wildcard [Object]
        # @param prefix [String]
        # @return [String, nil]
        def qname_prefix_namespace(wildcard, prefix)
          owner = @wildcard_owner_schemas[wildcard]
          return nil unless owner

          declarations = owner.respond_to?(:xmlns_declarations) &&
            owner.xmlns_declarations
          declarations.is_a?(Hash) ? declarations[prefix] : nil
        end

        # Whether a GLOBAL attribute declaration for the expanded name
        # exists in the schema — the 1.1 notQName ##defined test for
        # attribute wildcards. The xml namespace's spec-built-in
        # attributes are deliberately NOT declarations of this schema
        # (wild083: xml:space stays admitted under ##defined).
        #
        # @param name [String] local attribute name
        # @param namespace_uri [String] instance attribute namespace
        # @return [Boolean]
        def global_attribute_declared?(name, namespace_uri)
          return false if namespace_uri.to_s.empty?

          candidates = @attributes[name]
          candidates.any? do |_attribute, namespace|
            namespace_matches?(namespace, namespace_uri)
          end
        end

        # Every global element declaration, for the transitive
        # substitution-group walk the ##definedSibling exclusion runs.
        #
        # @return [Array<Lutaml::Xml::Schema::Xsd::Element>]
        def global_elements
          @elements.flat_map do |_name, candidates|
            candidates.select { |_element, _ns, kind| kind == :top }
              .map(&:first)
          end
        end

        # The exact namespace a PREFIXED ref particle names, when the
        # owning document's prefix map is retained (0.8.167+); nil
        # otherwise (the owner-namespace heuristic applies).
        #
        # @param particle [Object]
        # @return [String, nil]
        def ref_namespace(particle)
          @ref_namespaces[particle]
        end

        def index_schema(index, schema, held_signatures = [],
                         chameleon_namespace = nil)
          # A no-namespace document reached through xs:include is a
          # chameleon: ONLY its absent target namespace converts to the
          # includer's (XSD 1.0 §4.2.1 clause 3.2). Form and derivation
          # defaults are read from each declaration's OWN <schema>
          # ancestor — the chameleon document — because §3.2.2/§3.3.2
          # map form against the <schema> ancestor of the declaration,
          # which the namespace conversion never replaces (schD10:
          # unprefixed group members of a defaults-absent chameleon
          # stay unqualified beside a qualified includer).
          raw_namespace = schema.target_namespace
          chameleon = raw_namespace.to_s.empty? && chameleon_namespace
          namespace = chameleon ? chameleon_namespace : raw_namespace
          register_ref_namespaces(schema)
          Array(schema.element).each do |element|
            index_element(index, element, namespace, :top, schema)
            # A global element's INLINE complexType carries local
            # attribute declarations too — their form resolution was
            # only indexed for named types (idG027/idH025).
            index_local_attributes(element.complex_type, namespace, schema)
          end
          Array(schema.complex_type).each do |complex_type|
            index_type(index, complex_type, namespace, schema)
            index_local_attributes(complex_type, namespace, schema)
          end
          Array(schema.simple_type).each do |simple_type|
            @namespaces[simple_type] = namespace
            @owner_schemas[simple_type] = schema
          end
          Array(schema.attribute).each do |attribute|
            index_attribute(attribute, namespace, schema)
          end
          Array(schema.attribute_group).each do |group|
            name = group.name.to_s
            @attribute_groups[name] = group unless name.empty?
            # The group's own effective target namespace — a chameleon
            # document's wildcards evaluate against the includer's
            # (wildZ013c), a named document's against its own.
            @namespaces[group] = namespace unless name.empty?
            Array(group.attribute).each do |member|
              index_local_attribute(member, namespace, schema)
            end
          end
          Array(schema.group).each do |group|
            each_particle_element(group, schema) do |element|
              index_element(index, element, namespace, :inline, schema)
            end
          end
          # lutaml-model nests resolved xs:import / xs:include targets
          # as child Schema objects (raw Import models stay for
          # unresolvable locations); their declarations validate too.
          # Only includes pass the includer's namespace down — imports
          # never chameleonize.
          Array(schema.include).each do |nested|
            next unless nested.is_a?(Lutaml::Xml::Schema::Xsd::Schema)
            next if held_signatures.include?(schema_signature(nested))

            index_schema(index, nested, held_signatures, namespace)
          end
          Array(schema.import).each do |nested|
            next unless nested.is_a?(Lutaml::Xml::Schema::Xsd::Schema)
            next if held_signatures.include?(schema_signature(nested))

            index_schema(index, nested)
          end

          # xs:override (XSD 1.1 §4.2.4): the model composes the view
          # of the referenced document ON the override entry
          # (Override#composed — the target's components with this
          # override's same-named children substituted). The composed
          # view is the referenced document for every reference made
          # from here, so its declarations index like an included
          # document's (Override/over001-030: the overriding document
          # alone is the suite's listed schema — the target is reached
          # only through this composition).
          Array(schema.override).each do |entry|
            next unless entry.is_a?(Lutaml::Xml::Schema::Xsd::Override)

            view = entry.composed
            next unless view.is_a?(Lutaml::Xml::Schema::Xsd::Schema)
            next if held_signatures.include?(schema_signature(view))

            index_schema(index, view, held_signatures, namespace)
          end

          # xs:redefine replaces an attributeGroup with a body whose
          # self-reference is the §4.2.2 hook to the ORIGINAL
          # definition. lutaml-model does NOT chase the redefine
          # target, so the original document is parsed here (relative
          # to the defining file) and indexed; the original
          # declaration is kept for that hook and the redefining body
          # indexed under the name (attgC007/attgD036). Runs after the
          # nested descent so included declarations are already in.
          Array(schema.redefine).each do |red|
            index_redefine(index, schema, red, held_signatures, namespace)
          end
        end

        # xs:redefine replaces an attributeGroup with a body whose
        # self-reference is the §4.2.2 hook to the ORIGINAL
        # definition. lutaml-model does NOT chase the redefine
        # target, so the original document is parsed here (relative
        # to the defining file) and indexed; the original
        # declaration is kept for that hook and the redefining body
        # indexed under the name (attgC007/attgD036). Runs after the
        # nested descent so included declarations are already in.
        def index_redefine(index, schema, red, held_signatures, namespace)
          target_path = nil
          base = begin
            File.dirname(@repository.source_path_for(schema))
          rescue StandardError
            nil
          end
          if base && red.schema_path.to_s.match?(/\S/)
            candidate = File.expand_path(red.schema_path.to_s, base)
            target_path = candidate if File.exist?(candidate)
          end
          target = nil
          if target_path
            begin
              target = Lutaml::Xml::Schema::Xsd.parse(
                File.read(target_path), location: target_path
              )
              @redefined_targets << target
              index_schema(index, target, held_signatures, namespace)
            rescue StandardError
              nil
            end
          end
          # Names the body redefines: served by the body, never by the
          # target originals.
          Array(red.complex_type).each do |body|
            name = body.name.to_s
            next if name.empty?

            @redefined_body_names << name
            original = target && Array(target.complex_type).find do |ct|
              ct.name == name
            end
            @redefined_complex_bodies[name] = body
            @redefined_complex_originals[body] = original if original
            index_type(index, body, namespace, schema)
            index_local_attributes(body, namespace, schema)
          end
          Array(red.simple_type).each do |body|
            name = body.name.to_s
            next if name.empty?

            @redefined_body_names << name
            # The body IS the effective type (§4.2.2): every reference
            # to the name — including the target document's own — sees
            # the redefined facets.
            @redefined_simple_bodies[name] = body
          end
          Array(red.attribute_group).each do |group|
            name = group.name.to_s
            next if name.empty?

            original = @attribute_groups[name]
            @redefined_originals[name] = original if original
            @attribute_groups[name] = group
            @namespaces[group] = namespace
          end
          Array(red.group).each do |group|
            name = group.name.to_s
            next if name.empty?

            original = target && Array(target.group).find do |candidate|
              candidate.name == name
            end
            @redefined_groups[name] = group
            mark_group_self_refs(group, name, original) if original
            each_particle_element(group, schema) do |element|
              index_element(index, element, namespace, :inline, schema)
            end
          end
        end

        # Mark group REF particles inside a redefine body that name the
        # body's own group: they resolve to the ORIGINAL target group.
        #
        # @return [void]
        def mark_group_self_refs(node, name, original)
          return unless node

          if node.is_a?(Array)
            node.each { |child| mark_group_self_refs(child, name, original) }
            return
          end
          if node.is_a?(Lutaml::Xml::Schema::Xsd::Group) &&
              node.ref.to_s.match?(/\S/) &&
              node.ref.to_s.split(":").last == name
            @redefined_group_self_refs[node] = original
          end
          accessors = (CONTAINER_NESTED_KINDS[node.class] || []) +
            (CONTAINER_LEAF_KINDS[node.class] || [])
          accessors.each do |kind|
            Array(node.public_send(kind)).each do |child|
              mark_group_self_refs(child, name, original)
            end
          end
        end

        def index_attribute(attribute, namespace, schema = nil)
          return unless attribute
          return if attribute.name.nil? || attribute.name.empty?
          # XSD 1.1 §4.2: a conditionally-excluded declaration is inert.
          return unless vc_included?(attribute)

          # Global attributes are always qualified.
          @namespaces[attribute] = namespace
          @owner_schemas[attribute] = schema if schema
          @expected_attribute_namespaces[attribute] = namespace.to_s
          @attributes[attribute.name] << [attribute, namespace]
        end

        # Attribute declarations carried by a complex type body itself:
        # direct children plus extension/restriction attribute lists
        # (attribute-group members index through their group).
        def index_local_attributes(type, namespace, schema)
          return unless type.is_a?(Lutaml::Xml::Schema::Xsd::ComplexType)

          Array(type.attribute).each do |attribute|
            index_local_attribute(attribute, namespace, schema)
          end
          CONTENT_KINDS.each do |content_kind|
            content = type.public_send(content_kind)
            next unless content

            CONTENT_PART_KINDS.each do |part_kind|
              Array(content.public_send(part_kind)).each do |part|
                Array(part.attribute).each do |attribute|
                  index_local_attribute(attribute, namespace, schema)
                end
              end
            end
          end
        end

        # A local attribute's expected instance namespace: its explicit
        # form wins over the owner schema's attributeFormDefault;
        # qualified forms carry the owner schema's target namespace
        # (XSD 1.0 §3.2.2). An explicit targetNamespace on the local
        # declaration wins over both (XSD 1.1 §3.2.3 — s3_2_3v01).
        def index_local_attribute(attribute, namespace, schema)
          return unless attribute
          return if attribute.name.nil? || attribute.name.empty?

          @namespaces[attribute] = namespace
          @owner_schemas[attribute] = schema if schema
          explicit = attribute.target_namespace.to_s
          @expected_attribute_namespaces[attribute] =
            if explicit.match?(/\S/)
              explicit
            else
              case attribute.form.to_s
              when "qualified"
                namespace.to_s
              when "unqualified"
                ""
              else
                if schema.attribute_form_default.to_s == "qualified"
                  namespace.to_s
                else
                  ""
                end
              end
            end
        end

        def index_element(index, element, namespace, kind, schema)
          return unless element
          # XSD 1.1 §4.2: a conditionally-excluded declaration is inert.
          return unless vc_included?(element)

          @namespaces[element] = namespace
          @owner_schemas[element] = schema
          @expected_namespaces[element] =
            effective_element_namespace(element, namespace, kind, schema)
          @block_defaults[element] = schema.block_default
          @declaration_kinds[element] = kind
          @attribute_form_defaults[element] = schema.attribute_form_default
          unless element.name.nil? || element.name.empty?
            index[element.name] << [element, namespace, kind]
          end
          if element.complex_type
            index_type(index, element.complex_type, namespace, schema)
          end
        end

        # Form-aware expected namespace (XSD 1.0 §3.3.2): explicit form
        # wins, absent form follows elementFormDefault, and top-level
        # declarations are always qualified.
        def effective_element_namespace(element, namespace, kind, schema)
          explicit = element.target_namespace.to_s
          return explicit if explicit.match?(/\S/)

          form = element.form.to_s
          return nil if form == "unqualified"
          return namespace if form == "qualified"
          return namespace if kind == :top

          schema.element_form_default.to_s == "qualified" ? namespace : nil
        end

        def index_type(index, complex_type, namespace, schema)
          return unless complex_type

          @namespaces[complex_type] = namespace
          @owner_schemas[complex_type] = schema
          @block_defaults[complex_type] = schema.block_default
          each_particle_element(complex_type, schema) do |element|
            index_element(index, element, namespace, :inline, schema)
          end
        end

        def each_particle_element(node, schema, &block)
          return unless node

          if node.is_a?(Array)
            node.each { |child| each_particle_element(child, schema, &block) }
            return
          end
          return if visited_particle?(node)

          nested = CONTAINER_NESTED_KINDS[node.class]
          return unless nested

          nested.each do |kind|
            Array(node.public_send(kind)).each do |particle|
              each_particle_element(particle, schema, &block) if particle
            end
          end
          (CONTAINER_LEAF_KINDS[node.class] || []).each do |kind|
            Array(node.public_send(kind)).each do |leaf|
              # xs:any wildcards and xs:group references are not element
              # declarations; the index holds Element models only.
              yield leaf if leaf.is_a?(Lutaml::Xml::Schema::Xsd::Element)
            end
          end

          if node.is_a?(Lutaml::Xml::Schema::Xsd::ComplexType)
            walk_complex_content(node, schema, &block)
          end
        end

        def walk_complex_content(node, schema, &block)
          content = node.complex_content
          return unless content

          %i[extension restriction].each do |kind|
            part = content.public_send(kind)
            each_particle_element(part, schema, &block) if part
          end
        end

        # Particle collections can be cyclic in parsed models (a nested
        # sequence pointing back at its container); visit each node once.
        def visited_particle?(node)
          @visited ||= {}.compare_by_identity
          return true if @visited[node]

          @visited[node] = true
          false
        end
      end
    end
  end
end
