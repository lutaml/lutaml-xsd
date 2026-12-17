# frozen_string_literal: true

module Lutaml
  module Xsd
    module Validation
      # Wildcard namespace-range and content-model containment queries
      # shared by the rule engine's subtree walk and the particle
      # walking rules.
      module WildcardScope
        # Container classes and the child-particle accessors each
        # supports (Class-keyed: the model classes differ in shape).
        # `any` on All: XSD 1.1 permits a wildcard inside xs:all
        # (wild052/wild072), and the 1.0 accessors never saw it.
        PARTICLE_CHILD_ACCESSORS = {
          Lutaml::Xml::Schema::Xsd::Sequence =>
            %i[element any sequence choice group],
          Lutaml::Xsd::Choice => %i[element any sequence choice group],
          Lutaml::Xml::Schema::Xsd::Choice =>
            %i[element any sequence choice group],
          Lutaml::Xsd::All => %i[element any],
          Lutaml::Xml::Schema::Xsd::All => %i[element any],
        }.freeze

        def expand_group_container(group, repository, depth = 0)
          return [] unless repository
          return [] if depth > 5

          declaration = repository.resolve_group_reference(group)
          return [] unless declaration

          container = Array(declaration.sequence).first ||
            Array(declaration.choice).first || Array(declaration.all).first
          container ? [container] : []
        end

        # processContents defaults to strict when absent (XSD 1.0
        # §3.9.2); wildZ001/wildO006 rely on the default.
        #
        # @return [String]
        def wildcard_process_mode(wildcard)
          mode = wildcard.process_contents.to_s
          mode.empty? ? "strict" : mode
        end

        def collect_wildcards(particle, repository, depth = 0)
          return [] if particle.nil? || depth > 8

          case particle
          when Lutaml::Xml::Schema::Xsd::Any
            return [particle]
          when Lutaml::Xml::Schema::Xsd::Group
            return expand_group_container(particle, repository).flat_map do |container|
              collect_wildcards(container, repository, depth + 1)
            end
          end

          accessors = PARTICLE_CHILD_ACCESSORS.find do |klass, _|
            particle.is_a?(klass)
          end&.last
          return [] unless accessors

          accessors.flat_map do |accessor|
            Array(particle.public_send(accessor)).flat_map do |child|
              collect_wildcards(child, repository, depth + 1)
            end
          end
        end

        # Whether a wildcard's namespace constraint admits the child.
        #
        # The 1.1 additions ride the same predicate: `notNamespace`
        # complements the namespace set, and `notQName` removes specific
        # expanded names — QName items (unprefixed = no namespace),
        # ##defined (a global declaration exists) and ##definedSibling
        # (a declaration among the wildcard's content-model siblings,
        # substitution members included).
        def wildcard_permits?(wildcard, parent, child, repository)
          child_ns = child.namespace_uri.to_s
          # ##other keeps the declaration-based resolution it always
          # had (wildZ013c); the 1.1 ns-set tokens resolve against the
          # wildcard's own type document (wild053).
          other_target = content_model_target_namespace(parent, repository)
          return false unless
            wildcard_namespace_admits?(wildcard, child_ns,
                                       wildcard_target_namespace(wildcard,
                                                                 parent,
                                                                 repository),
                                       other_target)

          !wildcard_qname_excluded?(wildcard, child.name, child_ns,
                                    repository, parent)
        end

        # The namespace-set admission shared by the element and
        # attribute wildcard predicates: the 1.0 `namespace` list, or
        # the 1.1 `notNamespace` complement of one.
        #
        # @param wildcard [#namespace, #not_namespace]
        # @param ns [String] the child's namespace
        # @param target [String, nil] the ns-set tokens' target namespace
        # @param other_target [String, nil] ##other's resolution
        # @return [Boolean]
        def wildcard_namespace_admits?(wildcard, child_ns, target, other_target)
          excluded = wildcard.not_namespace.to_s
          if excluded.match?(/\S/)
            return excluded.split(/\s+/).none? do |entry|
              wildcard_namespace_entry_admits?(entry, child_ns, target)
            end
          end

          case wildcard.namespace.to_s
          when "##any", ""
            true
          when "##other"
            # A chameleon document's ##other evaluates against its own
            # (absent) target (wildZ013c) — the caller's resolution
            # stands; do not "improve" it to the includer's.
            !child_ns.empty? && child_ns != other_target.to_s
          when "##local"
            child_ns.empty?
          when "##targetNamespace"
            child_ns == target.to_s
          else
            wildcard.namespace.to_s.split(/\s+/).any? do |entry|
              wildcard_namespace_entry_admits?(entry, child_ns, target)
            end
          end
        end

        # @return [Boolean]
        def wildcard_namespace_entry_admits?(entry, child_ns, target)
          case entry
          when "##local" then child_ns.empty?
          when "##targetNamespace" then child_ns == target.to_s
          else entry == child_ns
          end
        end

        # The 1.1 notQName exclusions.
        #
        # @param wildcard [#not_qname]
        # @param name [String] the child's local name
        # @param child_ns [String] the child's namespace
        # @param repository [SchemaDefinitionResolver, nil]
        # @param parent [Object, nil] the content-model owner, for the
        #   sibling declaration walk
        # @return [Boolean]
        def wildcard_qname_excluded?(wildcard, name, child_ns, repository,
                                     parent)
          items = wildcard.not_qname.to_s
          return false unless items.match?(/\S/)

          items.split(/\s+/).any? do |item|
            case item
            when "##defined"
              global_declaration_exists?(repository, name, child_ns, wildcard)
            when "##definedSibling"
              sibling_declared_names(wildcard, parent,
                                     repository).include?([name, child_ns])
            else
              qname_item_matches?(wildcard, item, name, child_ns, repository)
            end
          end
        end

        # @return [Boolean]
        def global_declaration_exists?(repository, name, child_ns, wildcard)
          return false unless repository

          if attribute_wildcard?(wildcard)
            repository.global_attribute_declared?(name, child_ns)
          else
            !repository.resolve_global(name, child_ns).nil?
          end
        end

        # @return [Boolean]
        def attribute_wildcard?(wildcard)
          wildcard.is_a?(Lutaml::Xml::Schema::Xsd::AnyAttribute)
        end

        # One notQName item against an expanded name. A prefixed item
        # resolves through its own document's bindings; an unprefixed
        # one names no namespace (QName resolution never applies a
        # default namespace).
        #
        # @return [Boolean]
        def qname_item_matches?(wildcard, item, name, child_ns, repository)
          prefix, local = item.split(":", 2)
          if local.nil?
            item_ns = ""
            item_name = prefix
          else
            item_ns = repository&.qname_prefix_namespace(wildcard,
                                                         prefix).to_s
            item_name = local
          end
          item_name == name && item_ns == child_ns
        end

        # The expanded names [name, namespace] the wildcard's sibling
        # ELEMENT declarations admit — the declarations in the same
        # content-model container, their substitution-group members
        # included (wild072: A is excluded beside its head a).
        # Memoized per wildcard identity.
        #
        # @return [Array<[String, String]>]
        def sibling_declared_names(wildcard, parent, repository)
          @sibling_names ||= {}.compare_by_identity
          return @sibling_names[wildcard] if @sibling_names.key?(wildcard)

          @sibling_names[wildcard] = compute_sibling_declared_names(
            wildcard, parent, repository
          )
        end

        # @return [Array<[String, String]>]
        def compute_sibling_declared_names(wildcard, parent, repository)
          return [] unless repository && parent

          declaration = repository.resolve(parent.name, parent.namespace_uri)
          model = declaration && repository.content_model_for(declaration)
          container = find_wildcard_container(model, wildcard, repository, 0)
          return [] unless container

          collect_declared_particles(model, repository, 0)
            .reject { |particle| particle.equal?(wildcard) }
            .flat_map do |particle|
              particle_declared_names(particle, repository)
            end
        end

        # Every element declaration particle in a content model,
        # descending nested containers and group refs.
        #
        # @return [Array<Element>]
        def collect_declared_particles(particle, repository, depth,
                                       seen = nil)
          return [] if particle.nil? || depth > 8

          seen ||= {}.compare_by_identity
          return [] if seen.key?(particle)

          seen[particle] = true
          if particle.is_a?(Lutaml::Xsd::Element) ||
              particle.is_a?(Lutaml::Xml::Schema::Xsd::Element)
            return [particle]
          end
          if particle.is_a?(Lutaml::Xml::Schema::Xsd::Group)
            return expand_group_container(particle, repository).flat_map do |c|
              collect_declared_particles(c, repository, depth + 1, seen)
            end
          end
          collect_particles_of(particle).flat_map do |child|
            collect_declared_particles(child, repository, depth + 1, seen)
          end
        end

        # The innermost container whose DIRECT particles hold the
        # wildcard.
        #
        # @return [Object, nil]
        def find_wildcard_container(model, wildcard, repository, depth)
          return nil if model.nil? || depth > 8

          direct = collect_particles_of(model)
          return model if direct.any? { |particle| particle.equal?(wildcard) }

          direct.each do |particle|
            found = if particle.is_a?(Lutaml::Xml::Schema::Xsd::Group)
                      expand_group_container(particle, repository)
                    elsif particle.is_a?(Lutaml::Xsd::Sequence) ||
                        particle.is_a?(Lutaml::Xsd::Choice) ||
                        particle.is_a?(Lutaml::Xsd::All) ||
                        particle.is_a?(Lutaml::Xml::Schema::Xsd::Sequence) ||
                        particle.is_a?(Lutaml::Xml::Schema::Xsd::Choice) ||
                        particle.is_a?(Lutaml::Xml::Schema::Xsd::All)
                      [particle]
                    else
                      []
                    end
            found.each do |inner|
              hit = find_wildcard_container(inner, wildcard, repository,
                                            depth + 1)
              return hit if hit
            end
          end
          nil
        end

        # The element particles a container declares directly.
        #
        # @return [Array]
        def collect_sibling_particles(container)
          accessors = %i[element sequence choice all group any]
          accessors.filter_map do |accessor|
            next unless container.respond_to?(accessor)

            Array(container.public_send(accessor))
          end.flatten.select do |particle|
            particle.is_a?(Lutaml::Xsd::Element) ||
              particle.is_a?(Lutaml::Xml::Schema::Xsd::Element)
          end
        end

        # The expanded names a sibling declaration admits: its own,
        # plus every global declaration in its substitution group.
        #
        # @return [Array<[String, String]>]
        def particle_declared_names(particle, repository)
          head_name = (particle.ref || particle.name).to_s.split(":").last
          return [] if head_name.to_s.empty?

          declaration = resolve_sibling_declaration(particle, head_name,
                                                    repository)
          head_ns = declaration &&
            repository.expected_namespace_for(declaration).to_s
          names = [[head_name, head_ns.to_s]]
          names.concat(substitution_member_names(head_name, repository))
          names
        end

        # @return [Object, nil]
        def resolve_sibling_declaration(particle, head_name, repository)
          if particle.ref.to_s.include?(":")
            prefix = particle.ref.to_s.split(":").first
            item_ns = repository.ref_namespace(particle).to_s
            if item_ns.empty?
              item_ns = repository.qname_prefix_namespace(particle,
                                                          prefix).to_s
            end
            repository.resolve_global(head_name, item_ns)
          else
            repository.resolve_global(head_name, nil) ||
              repository.resolve_global(head_name, "")
          end
        end

        # The expanded names of every global declaration whose
        # substitution-group affiliation chains to this head.
        #
        # @return [Array<[String, String]>]
        def substitution_member_names(head_name, repository)
          repository.global_elements.filter_map do |candidate|
            next unless substitution_chains_to?(candidate, head_name,
                                                repository, 0)

            [candidate.name.to_s,
             repository.expected_namespace_for(candidate).to_s]
          end
        end

        # @return [Boolean]
        def substitution_chains_to?(declaration, head_name, repository,
                                    depth)
          return false if depth > 8

          heads = declaration.substitution_group.to_s
            .split(ValueSpace::XSD_WHITESPACE_RUN)
            .filter_map { |qname| qname.split(":").last }
            .reject(&:empty?)
          return false if heads.empty?
          return true if heads.include?(head_name)

          heads.any? do |head|
            parent = repository.resolve_global(head, nil) ||
              repository.resolve_global(head, "")
            parent && substitution_chains_to?(parent, head_name, repository,
                                              depth + 1)
          end
        end

        # The target namespace the wildcard's OWN tokens resolve
        # against: its containing TYPE's document, not the element that
        # references the type (wild053). ##other keeps the caller's
        # declaration-based resolution — the wildcard_target_namespace
        # path serves only the 1.1 ns-set tokens.
        #
        # @return [String, nil]
        def wildcard_target_namespace(_wildcard, parent, repository)
          return content_model_target_namespace(parent, repository) unless
            repository

          declaration = repository.resolve(parent.name,
                                           parent.namespace_uri)
          type = declaration && repository.type_of(declaration)
          type_tns = type && repository.target_namespace_for(type)
          return type_tns unless type_tns.nil?

          content_model_target_namespace(parent, repository)
        end

        # @return [String, nil] The target namespace of the declaration the
        #   content model belongs to.
        def content_model_target_namespace(parent, repository)
          return nil unless repository

          declaration = repository.resolve(parent.name, parent.namespace_uri)
          repository.target_namespace_for(declaration) if declaration
        end

        # The DIRECT particles of a content-model container (no group
        # expansion, no recursion).
        #
        # @return [Array]
        def collect_particles_of(container)
          accessors = PARTICLE_CHILD_ACCESSORS.find do |klass, _|
            container.is_a?(klass)
          end&.last
          return [] unless accessors

          accessors.flat_map do |accessor|
            next [] unless container.respond_to?(accessor)

            Array(container.public_send(accessor))
          end
        end

        # The stable identity a content claim is keyed by: the NATIVE
        # node for pipeline elements (moxml wrappers are not
        # identity-stable across accessor calls), the node itself for
        # anything else.
        #
        # @param node [Object]
        # @return [Object]
        def claim_key(node)
          inner = if node.is_a?(Lutaml::Xsd::Validation::XmlElement)
                    node.moxml_element
                  else
                    node
                  end
          inner.is_a?(Moxml::Node) ? inner.native : inner
        end
      end
    end
  end
end
