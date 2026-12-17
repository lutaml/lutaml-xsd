# frozen_string_literal: true

require_relative "../validation_rule"

module Lutaml
  module Xsd
    module Validation
      module Rules
        # Validates xs:key / xs:unique / xs:keyref identity constraints on
        # an instance element.
        #
        # Selector and field XPaths evaluate against the instance subtree.
        # Top-level unions split into one path each; namespace-prefixed
        # steps rewrite to local-name() tests (the adapter resolves no
        # namespace bindings). Scope: constraints declared on the element
        # itself; cross-element keyref scopes and recursive selector depth
        # are backlog items (TODO.conformance.md).
        class IdentityConstraintsRule < ValidationRule
          include ValueSpace

          # A tagged identity value: equality requires BOTH the
          # value-space family and the value to match, so disjoint
          # primitives (float vs decimal, boolean vs numeric) never
          # collide even on identical lexicals.
          ValueKey = Struct.new(:space, :value)

          # Per-constraint evaluation context threaded through the
          # selector walk.
          RowContext = Struct.new(:xml_element, :collector, :constraint,
                                  :kind, :target_prefix, :fields, :raws,
                                  :owner_element, :repository)

          # Container member accessors by CLASS — the parsed All
          # currently maps only element (the xs:any member is a
          # lutaml-model gap, #1287) and Choice maps no all, so the
          # walk must not probe accessors the class does not carry.
          CONTAINER_MEMBER_KINDS = {
            "Lutaml::Xml::Schema::Xsd::Sequence" =>
              %i[element any group sequence choice],
            "Lutaml::Xsd::Sequence" =>
              %i[element any group sequence choice],
            "Lutaml::Xml::Schema::Xsd::Choice" =>
              %i[element any group sequence choice],
            "Lutaml::Xsd::Choice" =>
              %i[element any group sequence choice],
            "Lutaml::Xml::Schema::Xsd::All" => %i[element],
            "Lutaml::Xsd::All" => %i[element],
          }.freeze

          NESTED_CONTAINER_KINDS = %i[sequence choice all].freeze
          CONTENT_KINDS = %i[complex_content simple_content].freeze
          DERIVATION_PART_KINDS = %i[extension restriction].freeze

          def category
            :identity
          end

          def description
            "Validates key, keyref and unique identity constraints"
          end

          # Constraint names this rule evaluated during the job. The
          # engine-findings arbitration consults it: the engine's unique
          # check is value-LEXICAL, so its duplicate findings for a
          # constraint the Ruby rule evaluated clean are value-space
          # false positives (idF012/013/014). Instance state lives one
          # registry = one job (IdUniquenessRule pattern).
          #
          # @return [Set<String>]
          def evaluated_constraints
            @evaluated_constraints ||= []
          end

          def validate(xml_element, schema_element, collector,
                       repository: nil)
            # `repository` is part of the element-scoped dispatch contract;
            # identity constraints resolve names against the declaration.
            return unless schema_element.is_a?(Lutaml::Xml::Schema::Xsd::Element)

            # Selector/field namespace prefixes resolve against the owner
            # schema's target namespace (the suite's single-namespace shapes).
            target_ns = repository&.target_namespace_for(schema_element).to_s

            # Key tables accumulate across the walk: a keyref whose
            # `refer` names a key declared on an ANCESTOR resolves
            # against the ancestor's rows (idZ008 — the key on A, the
            # keyref on the descendant A2). Instance document order
            # guarantees ancestors are processed before descendants.
            collected = @collected_keys ||= {}

            Array(schema_element.key).each do |constraint|
              evaluate_constraint(
                constraint, :key, xml_element, collector, repository,
                target_ns, collected, schema_element
              )
            end

            Array(schema_element.unique).each do |constraint|
              evaluate_constraint(
                constraint, :unique, xml_element, collector, repository,
                target_ns, collected, schema_element
              )
            end

            Array(schema_element.keyref).each do |constraint|
              constraint = resolve_constraint_reference(constraint,
                                                        repository,
                                                        target_ns)
              evaluated_constraints << constraint.name.to_s if constraint.name
              referred = refer_name(constraint) && collected[refer_name(constraint)]
              next if referred.nil?

              collect_values(xml_element, constraint, collector,
                             repository, target_ns, :keyref,
                             schema_element).each do |value|
                next if referred.include?(value)

                report_error(
                  collector,
                  code: "keyref_violation",
                  message: "Value '#{value}' does not match any " \
                           "'#{refer_name(constraint)}' key",
                  location: xml_element.xpath,
                  context: { value: value, refer: refer_name(constraint) },
                )
              end
            end
          end

          # One constraint's evaluation: a constraint carrying `ref`
          # resolves to the TOP-LEVEL definition it names (XSD 1.1
          # §3.11.2 — id040/id043's constraint-by-reference); the
          # global's name/selector/fields govern.
          #
          # @param owner_element [Object] the DECLARATION the
          #   constraint lives on (schema-side field descents read it)
          # @return [void]
          def evaluate_constraint(constraint, kind, xml_element, collector,
                                  repository, target_ns, collected,
                                  owner_element)
            constraint = resolve_constraint_reference(constraint,
                                                      repository,
                                                      target_ns)
            evaluated_constraints << constraint.name.to_s if constraint.name
            values = collect_values(xml_element, constraint, collector,
                                    repository, target_ns, kind,
                                    owner_element)
            code = if kind == :key
                     "duplicate_key_violation"
                   else
                     "duplicate_unique_violation"
                   end
            report_duplicates(collector, xml_element, constraint, values,
                              code)
            collected[constraint.name] = values if constraint.name
          end

          # The referenced global for a constraint with a non-empty
          # `ref`; the constraint itself when the reference is absent
          # or unresolvable.
          #
          # @return [Key, Unique, Keyref]
          def resolve_constraint_reference(constraint, repository,
                                           target_ns)
            reference = constraint.ref.to_s
            return constraint unless reference.match?(/\S/)

            repository&.resolve_identity_constraint(
              reference.split(":").last, target_ns
            ) || constraint
          end

          # The adapted form of a namespace-prefixed wildcard attribute
          # field (@ns:* — adapt_xpath's own emission). The engine xpath
          # answers EMPTY for namespace-uri() on attribute nodes, so
          # these fields select the element's attributes directly.
          ADAPTED_WILDCARD_ATTRIBUTE =
            /\A(?:attribute::?|@)\*\[namespace-uri\(\)='([^']*)'\]\z/

          private

          # Field values (and violation flags) for ONE selector-matched
          # node: per field, the supply value, the node's text/attr
          # value, or a non-simple verdict.
          #
          # @return [Array(Array, Boolean, Boolean)] [values, ambiguous,
          #   non_simple]
          def evaluate_field_row(node, fields, raws, constraint,
                                 owner_element, repository)
            values = []
            nodes = []
            ambiguous = false
            non_simple = false
            fields.each_with_index do |field, index|
              matched = field_nodes(node, field)
              nodes << matched.first
              # A field evaluating to a node-set with more than one
              # member violates the constraint (XSD 1.0 §3.11.4).
              ambiguous = true if matched.size > 1
              values << if matched.first.nil?
                          field_supply_value(node, field, repository)
                        elsif !matched.first.is_a?(Moxml::Element) &&
                            skip_governed_attribute?(node, matched.first,
                                                     repository)
                          # A skip-wildcard-governed attribute is not
                          # assessed, so it supplies no identity-
                          # constraint value: the field treats it as
                          # absent (idZ015).
                          nil
                        elsif matched.first.is_a?(Moxml::Element) &&
                            field_node_non_simple?(
                              matched.first, constraint, raws[index],
                              owner_element, repository
                            )
                          # An element field hitting an element with
                          # ELEMENT children (complex content), or one
                          # DECLARED non-simple (complex content or
                          # xsd:anyType — the typeless default), supplies
                          # no identity value: the field "does evaluate
                          # to a node of non-simple type" (idK012/idZ010).
                          non_simple = true
                          nil
                        else
                          field_node_value(matched.first)
                        end
            end
            [values, nodes, ambiguous, non_simple]
          end

          def collect_values(xml_element, constraint, collector, repository,
                             target_namespace, kind, owner_element)
            context = RowContext.new(
              xml_element, collector, constraint, kind,
              target_namespace_prefix(repository, target_namespace),
              field_xpaths(constraint, target_namespace),
              raw_fields(constraint), owner_element, repository
            )
            selector_xpaths(constraint, target_namespace).flat_map do |selector|
              Array(xml_element.moxml_element.xpath(selector))
                .reject { |node| node_skip_suppressed?(node, repository) }
                .map do |node|
                assess_field_row(node, context)
              end
            end.compact
          end

          # A node inside a skip-wildcard subtree is NOT assessed, so
          # an identity-constraint selector does not select it — it
          # contributes no row at all (wild101.v2: the note under the
          # wrapper's skip-any carries no key; wild101.v3: its
          # duplicate id is not a row). The check climbs the ancestor
          # chain: an edge is skip-governed when the parent element's
          # declaration's CONTENT model holds a skip wildcard admitting
          # the child's namespace.
          #
          # @return [Boolean]
          def node_skip_suppressed?(node, repository)
            parent = node.parent
            child = node
            while parent.is_a?(Moxml::Element)
              declaration = repository&.resolve(parent.name,
                                                parent.namespace_uri)
              return true if declaration &&
                edge_skip_suppressed?(declaration, child,
                                      repository)

              child = parent
              parent = parent.parent
            end
            false
          end

          # Whether the child's edge to its parent is skip-governed:
          # the parent's declaration's content model holds a skip
          # wildcard admitting the child's namespace, and no element
          # particle in that model claims the child (a particle-
          # claimed child is assessed regardless).
          #
          # @return [Boolean]
          def edge_skip_suppressed?(declaration, child, repository)
            type = declaration.complex_type ||
              repository&.resolve_type(declaration)
            target_ns = repository&.target_namespace_for(declaration)
            skip_present = content_skip_wildcards(type, repository,
                                                  0).any? do |wildcard|
              wildcard_process_mode(wildcard) == "skip" &&
                wildcard_admits_namespace?(wildcard,
                                           child.namespace_uri.to_s,
                                           target_ns)
            end
            return false unless skip_present

            !content_element_names(type, repository, 0).include?(child.name)
          end

          # Every xs:any particle reachable from the type's CONTENT
          # model: the type body's containers (sequence/choice/all —
          # ComplexType itself carries no direct wildcard), derivation
          # bodies, and group-ref expansions. Attribute wildcards are
          # the attribute_skip_wildcards walk's concern.
          #
          # @return [Array<Lutaml::Xml::Schema::Xsd::Any>]
          def content_skip_wildcards(type, repository, depth)
            return [] if depth > 4 || type.nil?
            return [] unless
              type.is_a?(Lutaml::Xml::Schema::Xsd::ComplexType)

            wildcards = []
            content_containers(type).each do |container|
              wildcards.concat(container_any_wildcards(container,
                                                       repository,
                                                       depth + 1))
            end
            wildcards
          end

          # The type's top-level content containers: the direct body's
          # sequence/choice/all and the containers of derivation
          # bodies.
          #
          # @return [Array]
          def content_containers(type)
            containers = []
            %i[sequence choice all].each do |kind|
              containers.concat(Array(type.public_send(kind)))
            end
            CONTENT_KINDS.each do |content_kind|
              content = type.public_send(content_kind)
              next unless content

              DERIVATION_PART_KINDS.each do |part_kind|
                Array(content.public_send(part_kind)).each do |part|
                  NESTED_CONTAINER_KINDS.each do |kind|
                    containers.concat(Array(part.public_send(kind)))
                  end
                end
              end
            end
            containers
          end

          # Nested any wildcards below a container: its own any
          # members, nested containers, and group-ref expansions.
          #
          # @return [Array<Lutaml::Xml::Schema::Xsd::Any>]
          def container_any_wildcards(container, repository, depth)
            return [] if depth > 4 || container.nil?

            kinds = CONTAINER_MEMBER_KINDS.fetch(container.class.name, [])
            wildcards = Array(container.any) if
              kinds.include?(:any)
            wildcards ||= []
            (%i[sequence choice all] & kinds).each do |kind|
              Array(container.public_send(kind)).each do |nested|
                wildcards.concat(container_any_wildcards(nested,
                                                         repository,
                                                         depth + 1))
              end
            end
            return wildcards unless kinds.include?(:group)

            Array(container.group).each do |group|
              wildcards.concat(group_any_wildcards(group, repository,
                                                   depth))
            end
            wildcards
          end

          # @return [Array<Lutaml::Xml::Schema::Xsd::Any>]
          def group_any_wildcards(group, repository, depth)
            return [] if depth > 4

            local = (group.ref || group.name).to_s.split(":").last
            declaration = local && repository&.resolve_group(local)
            return [] unless declaration

            container = Array(declaration.sequence).first ||
              Array(declaration.choice).first ||
              Array(declaration.all).first
            container_any_wildcards(container, repository, depth + 1)
          end

          # Local names of the element/ref particles reachable from the
          # type's content model — a child matching one of these is
          # PARTICLE-CLAIMED and assessed even when a skip wildcard
          # elsewhere in the model would admit it.
          #
          # @return [Array<String>]
          def content_element_names(type, repository, depth)
            return [] if depth > 4 || type.nil?
            return [] unless
              type.is_a?(Lutaml::Xml::Schema::Xsd::ComplexType)

            names = []
            content_containers(type).each do |container|
              names.concat(container_element_names(container, repository,
                                                   depth + 1))
            end
            names.compact
          end

          # @return [Array<String>]
          def container_element_names(container, repository, depth)
            return [] if depth > 4 || container.nil?

            kinds = CONTAINER_MEMBER_KINDS.fetch(container.class.name, [])
            names = if kinds.include?(:element)
                      Array(container.element).map do |particle|
                        (particle.ref || particle.name).to_s.split(":").last
                      end
                    else
                      []
                    end
            (%i[sequence choice all] & kinds).each do |kind|
              Array(container.public_send(kind)).each do |nested|
                names.concat(container_element_names(nested, repository,
                                                     depth + 1))
              end
            end
            return names unless kinds.include?(:group)

            Array(container.group).each do |group|
              local = (group.ref || group.name).to_s.split(":").last
              declaration = local && repository&.resolve_group(local)
              next unless declaration

              nested = Array(declaration.sequence).first ||
                Array(declaration.choice).first ||
                Array(declaration.all).first
              names.concat(container_element_names(nested, repository,
                                                   depth + 1))
            end
            names
          end

          # One selector-matched node: report the row's structural
          # violations and return its canonical identity value, or nil
          # when the row contributes nothing.
          #
          # @return [ValueKey, String, Array, nil]
          def assess_field_row(node, context)
            fields = context.fields
            values, nodes, ambiguous, non_simple =
              evaluate_field_row(node, fields, context.raws,
                                 context.constraint, context.owner_element,
                                 context.repository)

            if ambiguous
              report_error(
                context.collector,
                code: "field_node_set_violation",
                message: "Field #{fields.join(', ')} evaluates to " \
                         "more than one node in '#{node.name}'",
                location: context.xml_element.xpath,
                context: { constraint: context.constraint.name },
              )
              return nil
            end

            if non_simple
              report_error(
                context.collector,
                code: "field_non_simple_type_violation",
                message: "Field #{fields.join(', ')} of #{context.kind} " \
                         "'#{context.constraint.name}' evaluates to a " \
                         "node of non-simple type in '#{node.name}'",
                location: context.xml_element.xpath,
                context: { constraint: context.constraint.name },
              )
              return nil
            end

            # A qualified node has every field present; an absent
            # field means the node does not contribute a row —
            # except for xs:KEY, where a selected node whose fields
            # do not all evaluate is itself an error (XSD 1.0
            # §3.11.4; xmllint: "Not all fields of key
            # identity-constraint evaluate to a node").
            if values.any?(&:nil?)
              return nil unless context.kind == :key
              return nil if out_of_scope_fields?(values, context.constraint,
                                                 context.target_prefix)

              report_error(
                context.collector,
                code: "key_field_absent_violation",
                message: "Not all fields of key " \
                         "'#{context.constraint.name}' evaluate to a " \
                         "node in '#{node.name}'",
                location: context.xml_element.xpath,
                context: { constraint: context.constraint.name },
              )
              return nil
            end

            canonical = fields.each_with_index.map do |field, index|
              declared = field_declared_type(node, field, context.repository,
                                             matched_node: nodes[index])
              value_key(values[index], declared, context.repository,
                        nodes[index])
            end
            canonical.length == 1 ? canonical.first : canonical
          end

          # The declared type local name of the field's node: attribute
          # fields resolve through the selector node's declaration's
          # type; element fields through their own declaration — or the
          # instance's xsi:type when it overrides (the field's value
          # space follows the INSTANCE type, idF-class).
          #
          # @return [String, nil]
          def field_declared_type(node, field, repository, matched_node: nil)
            if field.to_s.start_with?("@")
              attr_local = field.sub(/\A@/, "").sub(/\A[\w.-]+:/, "")
              parent_decl = repository&.resolve(node.name,
                                                node.namespace_uri)
              parent_type = parent_decl&.complex_type ||
                repository&.resolve_type(parent_decl)
              return nil unless parent_type

              repository.declared_attribute_type(parent_type, attr_local)
            else
              target = matched_node.is_a?(Moxml::Element) ? matched_node : node
              override = target.attributes.find do |candidate|
                candidate.name == "type" && candidate.namespace&.uri ==
                  XSI_NAMESPACE
              end
              override_value = override && override.value.to_s
              override_parts = override_value&.split(":")
              override_local = override_parts&.last
              prefixed_builtin =
                override_parts && %w[xs xsd].include?(override_parts.first)
              # The field's value space follows the INSTANCE type — a
              # built-in override (xs:boolean) counts even though no
              # schema document declares it.
              builtin_override = override_local && (
                repository&.resolve_named_type(override_local) ||
                prefixed_builtin
              )
              return override_local if builtin_override

              repository&.resolve(target.name, target.namespace_uri)
                &.type.to_s.split(":").last.then do |t|
                  t.to_s.empty? ? nil : t
                end
            end
          end

          # Identity values compare in the field's VALUE space. Numeric
          # primitives tag the key with their family: decimal and its
          # integer derivatives share one space (decimal 1 equals
          # integer 1, idL090), while float/double are a disjoint
          # primitive (float 1 is NOT decimal 1, idF013) and boolean is
          # its own space (boolean 1 is not decimal 1, idF012). Both
          # sides of a keyref canonicalize the same way, keeping them
          # symmetric.
          #
          # @return [ValueKey, String] a tagged key for typed fields, the
          #   raw lexical otherwise
          def value_key(raw, declared_local, repository, node = nil)
            if %w[QName NOTATION].include?(declared_local.to_s)
              qname = qname_field_key(raw, node)
              return ValueKey.new(:qname, qname) if qname
            end

            case repository&.value_space_family(declared_local)
            when :decimal
              ValueKey.new(:decimal, canonical_field_value(raw))
            when :float
              lexical = raw.to_s.strip
              ValueKey.new(:float, lexical == "NaN" ? :nan : lexical.to_f)
            when :boolean
              boolean_key(raw)
            when :temporal
              if declared_local == "time"
                time_key = time_field_key(raw)
                return ValueKey.new(:temporal, time_key) if time_key
              end
              require "date"
              # Instant equality for TIME fields: timezone shifts and
              # the 24:00 rollover denote the same time-of-day (the
              # Zone family: 05:00:00+05:00 = 00:00:00Z = 24:00:00Z).
              instant = DateTime.parse(raw.to_s.strip)
              key = declared_local == "time" ? (instant - DateTime.parse("2000-01-01T00:00:00+00:00")) % 1 : instant
              ValueKey.new(:temporal, key)
            when :duration
              # Duration equality: P28M = P2Y4M (months+seconds keys).
              key = duration_key(raw.to_s.strip)
              key ? ValueKey.new(:duration, key) : raw
            else
              raw
            end
          end

          # An xs:time field key: timezone-aware values normalize to a
          # UTC second offset (no cross-day folding — 02:00:00+14:00
          # is a different instant from 12:00:00Z, zone206.n02); a
          # timezone-less value lives in its own space (never equal to
          # a timezone-aware one, zone206.n01).
          #
          # @return [Array, nil]
          def time_field_key(raw)
            match = raw.to_s.strip.match(
              /\A(\d{2}):(\d{2}):(\d{2})(\.\d+)?(Z|[+-]\d{2}:\d{2})?\z/,
            )
            return nil unless match

            hour = match[1].to_i
            minute = match[2].to_i
            second = match[3].to_i
            fraction = if match[4]
                         Rational(match[4].delete(".").to_i,
                                  10**(match[4].length - 1))
                       else
                         0
                       end
            if hour == 24 && minute.zero? && second.zero? && fraction.zero?
              hour = 0
            end
            seconds = (hour * 3600) + (minute * 60) + second + fraction
            timezone = match[5]
            return [:local, seconds] if timezone.nil?
            return [:aware, seconds] if timezone == "Z"

            sign = timezone[0] == "-" ? -1 : 1
            offset = sign * ((timezone[1, 2].to_i * 3600) +
              (timezone[4, 2].to_i * 60))
            [:aware, seconds - offset]
          end

          # A QName field's value space is the resolved {namespace URI,
          # local name} pair — lexical prefixes denoting the same URI
          # compare equal (IdentityTestSuite p:abc = q:abc).
          #
          # @return [Array(String, String), nil]
          def qname_field_key(raw, node)
            text = raw.to_s.strip
            return nil if text.empty?

            if text.include?(":")
              prefix, local = text.split(":", 2)
            else
              prefix = nil
              local = text
            end
            return nil if local.to_s.empty?

            context = node
            context = context.parent if node.is_a?(Moxml::Attribute)
            namespaces = if context.is_a?(Moxml::Element)
                           context.in_scope_namespaces
                         else
                           []
                         end
            if prefix
              binding = namespaces.find do |candidate|
                candidate.prefix.to_s == prefix
              end
              return nil unless binding

              [binding.uri.to_s, local]
            else
              binding = namespaces.find do |candidate|
                candidate.prefix.nil? || candidate.prefix.to_s.empty?
              end
              [binding ? binding.uri.to_s : "", local]
            end
          end

          # A boolean key from a valid boolean lexical; anything else
          # keeps the raw lexical (the engine flags the invalid value,
          # and grouping stays lexical).
          #
          # @return [ValueKey, String]
          def boolean_key(raw)
            lexical = raw.to_s.strip
            return raw unless %w[true false 0 1].include?(lexical)

            ValueKey.new(:boolean, %w[true 1].include?(lexical))
          end

          # @return [Numeric, String]
          def canonical_field_value(raw)
            s = raw.to_s.strip
            return s unless s.match?(/\A[+-]?\d+(\.\d+)?\z/)

            f = s.to_f
            f == f.to_i ? f.to_i : f
          end

          # @param node [Moxml::Node] attribute or element node
          # @return [String, nil]
          def field_node_value(node)
            case node
            when Moxml::Attribute then node.value
            else node.text
            end
          end

          def field_nodes(node, adapted_field)
            wildcard = adapted_field.match(ADAPTED_WILDCARD_ATTRIBUTE)
            return Array(node.xpath(adapted_field)) unless wildcard

            namespace = Regexp.last_match(1)
            node.attributes.select do |attribute|
              attribute.namespace&.uri == namespace
            end
          end

          # The value an ABSENT attribute field still contributes: the
          # declaration's fixed/default supply (idF016/017). Element
          # fields and unresolvable declarations contribute nothing.
          #
          # @return [String, nil]
          def field_supply_value(node, field, repository)
            return nil unless field.to_s.start_with?("@")

            attr_local = field.sub(/\A@/, "").sub(/\A[\w.-]+:/, "")
            parent_decl = repository&.resolve(node.name, node.namespace_uri)
            parent_type = parent_decl&.complex_type ||
              repository&.resolve_type(parent_decl)
            return nil unless parent_type

            repository.declared_attribute_supply(parent_type, attr_local)
          end

          # Whether the instance attribute is governed by a SKIP
          # wildcard on the selector node's declaration: a skip-
          # governed attribute is not assessed, so it supplies no
          # identity-constraint field value (idZ015).
          #
          # @return [Boolean]
          def skip_governed_attribute?(element_node, attribute_node,
                                       repository)
            declaration = repository&.resolve(element_node.name,
                                              element_node.namespace_uri)
            return false unless declaration

            type = declaration.complex_type ||
              repository.resolve_type(declaration)
            return false unless type.is_a?(Lutaml::Xml::Schema::Xsd::ComplexType)

            target_ns = repository.target_namespace_for(declaration)
            attribute_ns = attribute_namespace(element_node, attribute_node)
            attribute_skip_wildcards(type, repository, 0).any? do |wildcard|
              wildcard_process_mode(wildcard) == "skip" &&
                wildcard_admits_namespace?(wildcard, attribute_ns, target_ns)
            end
          end

          # The attribute's namespace URI: the xpath result nodes are
          # adapter objects (leptris ResultAttr carries no namespace),
          # so the name-matched attribute on the MOXML element wrapper
          # resolves it.
          #
          # @return [String]
          def attribute_namespace(element_node, attribute_node)
            found = element_node.attributes.find do |candidate|
              candidate.name == attribute_node.name
            end
            found&.namespace&.uri.to_s
          end

          # The anyAttribute wildcards reachable from the type: its own,
          # content-part bodies, and attributeGroup members (nested
          # refs depth-guarded).
          #
          # @return [Array<Lutaml::Xml::Schema::Xsd::AnyAttribute>]
          def attribute_skip_wildcards(type, repository, depth)
            return [] if depth > 3

            wildcards = Array(type.any_attribute)
            Array(type.attribute_group).each do |group|
              wildcards.concat(Array(group.any_attribute))
              local = (group.ref || group.name).to_s.split(":").last
              declaration = local && repository.resolve_attribute_group(local)
              if declaration
                wildcards.concat(attribute_skip_wildcards(declaration,
                                                          repository,
                                                          depth + 1))
              end
            end
            content_kinds = %i[complex_content simple_content]
            part_kinds = %i[extension restriction]
            content_kinds.each do |content_kind|
              content = type.public_send(content_kind)
              next unless content

              part_kinds.each do |part_kind|
                Array(content.public_send(part_kind)).each do |part|
                  wildcards.concat(Array(part.any_attribute))
                end
              end
            end
            wildcards
          end

          # Whether the wildcard's namespace constraint admits the
          # attribute's namespace (mirrors WildcardScope#wildcard_permits?
          # for attribute nodes, against the declaration's target
          # namespace).
          #
          # @return [Boolean]
          def wildcard_admits_namespace?(wildcard, uri, target_ns)
            case wildcard.namespace.to_s
            when "##any", ""
              true
            when "##other"
              !uri.empty? && uri != target_ns.to_s
            when "##local"
              uri.empty?
            when "##targetNamespace"
              uri == target_ns.to_s
            else
              wildcard.namespace.to_s.split(/\s+/).any? do |entry|
                case entry
                when "##local" then uri.empty?
                when "##targetNamespace" then uri == target_ns.to_s
                else entry == uri
                end
              end
            end
          end

          # Whether an element field's node supplies no identity value:
          # it has element children, is declared non-simple (complex
          # content or xsd:anyType — the typeless default), or carries a
          # resolvable xsi:type override to a non-simple type — the
          # override governs the INSTANCE value space, so a simple
          # override keeps the field simple no matter what the schema
          # declares (idF-class).
          #
          # @param matched [Moxml::Element]
          # @return [Boolean]
          def field_node_non_simple?(matched, constraint, raw_field,
                                     owner_element, repository)
            override = override_governs_simple(matched, repository)
            return !override unless override.nil?

            matched.elements.any? ||
              declared_field_non_simple?(constraint, raw_field,
                                         owner_element, repository)
          end

          # The simple/non-simple verdict of the field node's xsi:type
          # override, or nil when the node has no resolvable override.
          #
          # @return [Boolean, nil]
          def override_governs_simple(node, repository)
            override = node.attributes.find do |candidate|
              candidate.name == "type" &&
                candidate.namespace&.uri == XSI_NAMESPACE
            end
            return unless override

            parts = override.value.to_s.split(":")
            local = parts.last
            return if local.nil? || local.empty?
            return local != "anyType" if %w[xs xsd].include?(parts.first)

            case repository&.resolve_named_type(local)
            when Lutaml::Xml::Schema::Xsd::SimpleType then true
            when Lutaml::Xml::Schema::Xsd::ComplexType then false
            end
          end

          # Whether the field's element declaration — reached by
          # descending the IC owner's content model through the raw
          # selector path, then the raw field step — is non-simple
          # (complex content or xsd:anyType). Unresolvable paths allow
          # no determination.
          #
          # @return [Boolean]
          def declared_field_non_simple?(constraint, raw_field,
                                         owner_element, repository)
            return false unless repository && owner_element

            owner_type = owner_element.complex_type ||
              repository.resolve_type(owner_element)
            raw_selectors(constraint).any? do |selector_raw|
              repository.field_declaration_simple(owner_type, selector_raw,
                                                  raw_field) == false
            end
          end

          def report_duplicates(collector, xml_element, constraint, values,
                                code)
            values.group_by(&:itself).each do |value, group|
              next unless group.length > 1

              report_error(
                collector,
                code: code,
                message: "Duplicate value '#{value}' for " \
                         "'#{constraint.name}'",
                location: xml_element.xpath,
                context: {
                  value: value,
                  constraint: constraint.name,
                  occurrences: group.length,
                },
              )
            end
          end

          def selector_xpaths(constraint, target_namespace)
            return [] unless constraint.selector

            selector = constraint.selector
            if selector.is_a?(Lutaml::Xml::Schema::Xsd::Selector)
              xpath_strings(selector.xpath, target_namespace)
            else
              xpath_strings(selector, target_namespace)
            end
          end

          def field_xpaths(constraint, target_namespace)
            Array(constraint.field).flat_map do |field|
              if field.is_a?(Lutaml::Xml::Schema::Xsd::Field)
                xpath_strings(field.xpath, target_namespace)
              else
                xpath_strings(field, target_namespace)
              end
            end
          end

          # Whether an absent field leaves a KEY row VIOLATED rather
          # than uncontributed. Identity-constraint XPaths resolve
          # against the SCHEMA document's namespace bindings: a field
          # prefixed with the target-namespace prefix is in scope and
          # its absence is a violation (idL087/089), while a
          # foreign-bound prefix (idG029's fooNS:col2) is out of the
          # constraint's scope and just drops the row. Unprefixed
          # steps are always in scope.
          #
          # @return [Boolean]
          def out_of_scope_fields?(values, constraint, target_prefix)
            raw = raw_fields(constraint)
            values.each_index.any? do |index|
              next false unless values[index].nil?

              prefix = raw[index].to_s[/\A@?([\w.-]+):/, 1]
              next false if prefix.nil?

              prefix != target_prefix.to_s
            end
          end

          # The prefix the owner schema document binds to the target
          # namespace — identity-constraint XPath prefixes resolve
          # against the schema document's declarations, not the
          # instance's.
          #
          # @return [String, nil]
          def target_namespace_prefix(repository, target_namespace)
            return nil unless target_namespace.to_s.match?(/\S/)

            schema = repository&.schemas&.find do |document|
              document.target_namespace == target_namespace
            end
            schema&.target_namespace_prefix
          end

          # The selector steps as WRITTEN (unions split the same way the
          # adapted list splits) — the declared-field determination
          # descends the schema through these.
          #
          # @return [Array<String>]
          def raw_selectors(constraint)
            raw = if constraint.selector.is_a?(Lutaml::Xml::Schema::Xsd::Selector)
                    constraint.selector.xpath
                  else
                    constraint.selector
                  end
            raw.to_s.split(/\s*\|\s*/).reject(&:empty?)
          end

          # The field steps as WRITTEN (unions split the same way the
          # adapted list splits) — the absent-row decision reads the
          # step's own namespace governance from these.
          #
          # @return [Array<String>]
          def raw_fields(constraint)
            Array(constraint.field).flat_map do |field|
              value =
                if field.is_a?(Lutaml::Xml::Schema::Xsd::Field)
                  field.xpath
                else
                  field
                end
              value.to_s.split(/\s*\|\s*/).reject(&:empty?)
                .map(&:strip).uniq
            end
          end

          # Selector/field values are either the raw XPath string or the
          # parsed xs:selector/xs:field model whose xpath attribute holds
          # it. Top-level unions split into one path each; prefixed
          # steps rewrite to local-name() tests — the adapter resolves
          # no namespace bindings, so "myNS:t" cannot evaluate as-is.
          def xpath_strings(value, target_namespace)
            case value
            when String
              value.split(/\s*\|\s*/).reject(&:empty?)
                .map { |p| adapt_xpath(p.strip, target_namespace) }.uniq
            else
              []
            end
          end

          # Rewrites namespace-prefixed steps to adapter-evaluable tests.
          # A prefixed NAME becomes a local-name() test (prefix-
          # insensitive, equivalent for the suite's single-namespace
          # shapes); a prefixed WILDCARD (`myNS:*`) becomes a
          # namespace-uri() test against the owner schema's target
          # namespace, untranslatable without it.
          #
          # @return [String]
          def adapt_xpath(path, target_namespace)
            adapted = path
              .gsub(/@([\w.-]+):([\w.*-]+)/) do
                name = Regexp.last_match(2)
                if name == "*" && target_namespace.to_s.match?(/\S/)
                  "@*[namespace-uri()='#{target_namespace}']"
                else
                  "@*[local-name()='#{name}']"
                end
              end
              .gsub(/(?<![@\w])([\w.-]+):([\w.*-]+)/) do
                name = Regexp.last_match(2)
                if name == "*"
                  if target_namespace.to_s.match?(/\S/)
                    "*[namespace-uri()='#{target_namespace}']"
                  else
                    "*"
                  end
                else
                  "*[local-name()='#{name}']"
                end
              end
            return adapted unless target_namespace.to_s.match?(/\S/)

            # Unprefixed element steps resolve to the schema's TARGET
            # namespace in identity-constraint XPaths (xmllint de-facto,
            # idH020) — the local-name() test is prefix-insensitive, the
            # same trade the prefixed rewrite makes.
            # The atomic group matters: a plain greedy name followed by
            # (?!:) backtracks (attribut|e) and mangles the attribute
            # axis into a corrupt step.
            adapted.gsub(%r{(^|/)((?>[a-zA-Z_][\w.-]*))(?!:)}) do
              "#{Regexp.last_match(1)}" \
                "*[local-name()='#{Regexp.last_match(2)}']"
            end
          end

          # Keyref `refer` as a string; nil when the model left it
          # unmapped (UninitializedClass — a lutaml-model mapping gap for
          # `map_attribute :refer`).
          def refer_name(constraint)
            refer = constraint.refer
            return nil unless refer.is_a?(String)

            text = refer.split(":").last
            text.to_s.empty? ? nil : text
          end
        end
      end
    end
  end
end
