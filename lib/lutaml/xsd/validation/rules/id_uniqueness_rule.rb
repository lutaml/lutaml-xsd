# frozen_string_literal: true

require_relative "../validation_rule"

module Lutaml
  module Xsd
    module Validation
      module Rules
        # IdUniquenessRule enforces built-in xs:ID uniqueness
        #
        # XSD 1.0 (the default dialect): an ID value is unique within
        # the document (elemZ016: two ID elements carrying the same
        # value are invalid). Several ID assignments on ONE element
        # sharing a value are the same assignment (id001.v01 —
        # id-one="eee" id-two="eee" is clean).
        #
        # XSD 1.1 relaxes the document-wide rule to a per-element
        # confinement: an ID value must appear within exactly ONE
        # element's neighborhood — the element's own ID attributes
        # plus the ID-typed text of its direct children. Repeats
        # inside one neighborhood are legal (id003.v01: two
        # <id>zzz</id> children of the same node, an id-one="aaa"
        # attribute alongside an <id>aaa</id> child); the same value
        # surfacing under a sibling element violates (id003.n01/.n02,
        # id001.n01).
        class IdUniquenessRule < ValidationRule
          include ValueSpace

          # The dialect the document is assessed against — the
          # ValidationJob wires this from the configuration before the
          # identity pass.
          attr_writer :schema_version

          def category
            :identity
          end

          def description
            "Validates built-in xs:ID value uniqueness within the document"
          end

          def schema_version
            @schema_version ||
              ValidationConfiguration::DEFAULT_SCHEMA_VERSION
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
            if neighborhood_mode?
              scan_neighborhoods(xml_element, schema_element, collector,
                                 repository)
            else
              scan_ids(xml_element, schema_element, collector, repository)
            end
          end

          private

          # XSD 1.1 assessment switches the registry to per-element
          # confinement.
          #
          # @return [Boolean]
          def neighborhood_mode?
            schema_version == ValidationConfiguration::XSD_11
          end

          # Depth-first scan recording every ID-typed value (1.0:
          # document-wide uniqueness).
          #
          # @return [void]
          def scan_ids(element, declaration, collector, repository)
            pairs = element_id_values(element, declaration, repository).map do |v|
              [v, :element]
            end

            attribute_id_declarations(declaration, repository).each do |attr|
              instance = element.attributes.find do |candidate|
                candidate.name == attr.name
              end
              if instance
                pairs << [instance.value, :attribute]
              elsif attribute_supply(attr).to_s.match?(/\S/)
                # An absent ID attribute's value constraint supplies
                # the ID (s3_3_4v29: id1 default="abc" referenced by
                # IDREFs; idZ011's fixed="a" doubles across the
                # maxOccurs="2" elements).
                pairs << [attribute_supply(attr), :attribute]
              end
            end

            pairs.each do |value, kind|
              record_id(value, element, kind, collector)
            end

            element.children.each do |child|
              child_declaration = repository.resolve(
                child.name, child.namespace_uri
              )
              next unless child_declaration

              scan_ids(child, child_declaration, collector, repository)
            end
          end

          # Depth-first scan under XSD 1.1: each element owns a
          # neighborhood of ID assignments — its own ID attributes and
          # the ID-typed text of its direct children — and a value may
          # live in exactly one neighborhood.
          #
          # @return [void]
          def scan_neighborhoods(element, declaration, collector,
                                 repository)
            attribute_neighborhood_values(element, declaration,
                                          repository).each do |value|
              record_id(value, element, :attribute, collector)
            end

            element.children.each do |child|
              child_declaration = repository.resolve(
                child.name, child.namespace_uri
              )
              next unless child_declaration

              element_id_values(child, child_declaration,
                                repository).each do |value|
                record_id(value, element, :element, collector)
              end
              scan_neighborhoods(child, child_declaration, collector,
                                 repository)
            end
          end

          # The element's own attribute-borne IDs: instance values,
          # then a declaration's default supply for absent attributes
          # (s3_3_4v29).
          #
          # @return [Array<String>]
          def attribute_neighborhood_values(element, declaration,
                                            repository)
            attribute_id_declarations(declaration, repository).map do |attr|
              instance = element.attributes.find do |candidate|
                candidate.name == attr.name
              end
              instance ? instance.value : attribute_supply(attr)
            end
          end

          # An absent ID attribute's supplied value: the default, else
          # the fixed value (fixed acts as a value constraint supply
          # when use is optional).
          #
          # @return [String, nil]
          def attribute_supply(attr)
            attr.default || attr.fixed
          end

          # The element's ID values: the text content when the
          # declaration is ID-typed, split into items when it is a LIST
          # of xs:ID (s3_3_4v15: "b1 b2 b3" assigns three IDs).
          #
          # @return [Array<String>]
          def element_id_values(xml_element, schema_element, repository)
            text = xml_element.text_content.to_s
            return [] if text.strip.empty?

            if list_of_id?(schema_element, repository)
              return xsd_split(text)
            end
            return [] unless id_typed?(schema_element, repository)

            [text]
          end

          # Whether the declaration's type is a whitespace list of
          # xs:ID — inline, a direct named type reference, or a
          # simpleContent extension whose base names one
          # (s3_3_4v15's listOfIDs).
          #
          # @return [Boolean]
          def list_of_id?(declaration, repository)
            inline = declaration.simple_type&.list
            return id_type_reference?(inline&.item_type.to_s) if inline

            base = if declaration.complex_type&.simple_content&.extension
                     declaration.complex_type.simple_content.extension
                       .base.to_s
                   else
                     declaration.type.to_s
                   end
            local = base.split(":").last.to_s
            return false unless local.match?(/\S/)

            named = repository&.resolve_named_type(local)
            list = if named.is_a?(Lutaml::Xml::Schema::Xsd::SimpleType)
                     named.list
                   end
            id_type_reference?(list&.item_type.to_s)
          end

          # Whether the declaration's type is xs:ID — a direct builtin
          # reference or an inline restriction of it.
          #
          # @return [Boolean]
          def id_typed?(declaration, _repository)
            id_type_reference?(declaration.type.to_s) ||
              id_type_reference?(
                declaration.simple_type&.restriction&.base.to_s,
              )
          end

          # @return [Boolean]
          def id_type_reference?(reference)
            parts = reference.split(":")
            parts.size == 2 && %w[xs xsd].include?(parts.first) &&
              parts.last == "ID"
          end

          # The declaration's own attribute particles typed xs:ID:
          # direct attributes, refs resolved to their declarations, and
          # attributeGroup members.
          #
          # @return [Array<Lutaml::Xml::Schema::Xsd::Attribute>]
          def attribute_id_declarations(schema_element, repository)
            type = schema_element.complex_type ||
              repository.resolve_type(schema_element)
            return [] unless type.is_a?(Lutaml::Xml::Schema::Xsd::ComplexType)

            particles = Array(type.attribute)
            # ID attributes nested in a derivation body (simpleContent/
            # complexContent extension or restriction) reach the type
            # the same way — id001's id-one/id-two declare exactly there.
            if type.complex_content
              %i[extension restriction].each do |shape|
                Array(type.complex_content.public_send(shape)).each do |part|
                  particles.concat(Array(part.attribute))
                end
              end
            end
            if type.simple_content
              %i[extension restriction].each do |shape|
                Array(type.simple_content.public_send(shape)).each do |part|
                  particles.concat(Array(part.attribute))
                end
              end
            end
            Array(type.attribute_group).each do |group|
              declaration = repository.resolve_attribute_group(
                (group.ref || group.name).to_s.split(":").last,
              )
              particles.concat(Array(declaration&.attribute))
            end

            particles.filter_map do |particle|
              resolved = particle
              unless particle.ref.to_s.empty?
                resolved = repository.resolve_attribute(
                  particle.ref.split(":").last, nil
                )
              end
              next nil unless resolved && id_typed?(resolved, repository)

              resolved
            end
          end

          # Report the value's appearance outside its registered
          # neighborhood (1.1) or its second document-wide occurrence
          # from a different node or subject (1.0). A single scan runs
          # per document.
          #
          # @return [void]
          def record_id(value, xml_element, kind, collector)
            return if value.nil? || value.to_s.empty?

            @seen_ids ||= {}

            owner = @seen_ids[value]
            duplicate = if owner.nil?
                          false
                        elsif neighborhood_mode?
                          !owner[:node].equal?(xml_element)
                        else
                          !(owner[:node].equal?(xml_element) &&
                            owner[:kind] == kind)
                        end

            if duplicate
              report_error(
                collector,
                code: "id_duplicate_violation",
                message: "ID value '#{value}' (#{kind}) is already " \
                         "used at #{owner[:node].xpath} (#{owner[:kind]})",
                location: xml_element.xpath,
                context: { value: value, first: owner[:node].xpath },
              )
            else
              @seen_ids[value] = { node: xml_element, kind: kind }
            end
          end
        end
      end
    end
  end
end
