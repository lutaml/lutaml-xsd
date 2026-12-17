# frozen_string_literal: true

module Lutaml
  module Xsd
    module Validation
      # Namespace-aware resolution of the instance xsi:type attribute.
      # The QName is resolved against the instance element's in-scope
      # namespaces (prefixed form uses the prefix binding; unprefixed
      # uses the default namespace), then matched to a named type in
      # that namespace.
      module XsiType
        XSI_NAMESPACE = "http://www.w3.org/2001/XMLSchema-instance"

        module_function

        # @return [XmlAttribute, nil]
        def attribute(xml_element)
          xml_element.attributes.find do |attr|
            attr.name == "type" && attr.namespace_uri == XSI_NAMESPACE
          end
        end

        # @return [String, nil] the whitespace-collapsed attribute value
        def reference(xml_element)
          attr = attribute(xml_element)
          return nil unless attr

          text = attr.value.to_s.strip
          text.empty? ? nil : text
        end

        # @return [Array(String, String), nil] prefix (nil when
        #   unprefixed) and local name
        def parts(xml_element)
          ref = reference(xml_element)
          return nil unless ref

          if ref.include?(":")
            ref.split(":", 2)
          else
            [nil, ref]
          end
        end

        # @return [String, nil] namespace URI for the prefix (nil when
        #   unprefixed and no default namespace is declared; nil also
        #   when the prefix is not bound)
        def namespace_for(xml_element, prefix)
          mox = xml_element.moxml_element
          namespaces = mox ? mox.in_scope_namespaces : []
          if prefix.nil?
            ns = namespaces.find do |candidate|
              candidate.prefix.nil? || candidate.prefix.to_s.empty?
            end
            ns ? ns.uri.to_s : ""
          else
            ns = namespaces.find do |candidate|
              candidate.prefix.to_s == prefix
            end
            ns&.uri&.to_s
          end
        end

        # @return [Object, nil] the named type definition the QName
        #   names in its resolved namespace
        def resolve(xml_element, repository)
          return nil unless repository

          parsed = parts(xml_element)
          return nil unless parsed

          prefix, local = parsed
          return nil if local.nil? || local.empty?

          namespace = namespace_for(xml_element, prefix)
          return nil if namespace.nil?

          repository.resolve_named_type_exact(local, namespace)
        end

        # @return [String, nil] normalized "xs:local" when the QName
        #   names a builtin in the XML Schema namespace
        def builtin_reference(xml_element)
          parsed = parts(xml_element)
          return nil unless parsed

          prefix, local = parsed
          return nil if prefix.nil? || local.nil? || local.empty?

          namespace = namespace_for(xml_element, prefix)
          bound = namespace == EngineContext::XSD_NAMESPACE
          unbound_xsd_prefix = namespace.nil? &&
            %w[xs xsd].include?(prefix)
          return nil unless bound || unbound_xsd_prefix

          "xs:#{local}"
        end

        # @return [String, nil]
        def local_name(xml_element)
          parsed = parts(xml_element)
          parsed && parsed[1]
        end
      end
    end
  end
end
