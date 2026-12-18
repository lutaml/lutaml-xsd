# frozen_string_literal: true

module Lutaml
  module Xml
    module Schema
      module Xsd
        # Attributes added by reopening don't participate in XML deserialization,
        # so they get Lutaml::Model::UninitializedClass (a truthy sentinel).
        # Override getters to return nil instead.
        module UninitializedGuard
          def self.guard(klass, *names)
            mod = Module.new do
              names.each do |name|
                define_method(name) do
                  val = super()
                  ::Lutaml::Model::Utils.uninitialized?(val) ? nil : val
                end
              end
            end
            klass.prepend(mod)
          end
        end

        class ComplexType < Base
          attribute :restriction, :restriction_complex_content
          attribute :type, :string
        end
        UninitializedGuard.guard(ComplexType, :restriction, :type)

        class SimpleType < Base
          attribute :sequence, :sequence
          attribute :choice, :choice
          attribute :all, :all
          attribute :group, :group
          attribute :type, :string
          attribute :complex_content, :complex_content
          attribute :simple_content, :simple_content
          attribute :attribute, :attribute, collection: true,
                                            initialize_empty: true
          attribute :attribute_group, :attribute_group, collection: true,
                                                        initialize_empty: true
        end
        UninitializedGuard.guard(SimpleType, :sequence, :choice, :all, :group,
                                 :type, :complex_content, :simple_content)

        class Element < Base
          attribute :target_namespace, :string
          attribute :complex_content, :complex_content
          attribute :simple_content, :simple_content
          attribute :sequence, :sequence
          attribute :choice, :choice
          attribute :all, :all
          attribute :group, :group
          attribute :restriction, :restriction_simple_type
          attribute :attribute, :attribute, collection: true,
                                            initialize_empty: true
          attribute :attribute_group, :attribute_group, collection: true,
                                                        initialize_empty: true

          # XSD 1.1 §3.3.2: a local element declaration may carry
          # targetNamespace; the upstream model does not map the
          # attribute yet (unlike Attribute's).
          xml do
            map_attribute :targetNamespace, to: :target_namespace
          end
        end
        UninitializedGuard.guard(Element, :target_namespace, :complex_content,
                                 :simple_content, :sequence, :choice, :all,
                                 :group, :restriction)

        # lutaml-model maps xs:all's occurrence bounds from the Ruby
        # attribute names (`min_occurs`) instead of the XML ones, so
        # minOccurs/maxOccurs on xs:all deserialize as nil. Re-map with
        # the XML names until the upstream mapping is fixed.
        class All < Base
          xml do
            map_attribute :minOccurs, to: :min_occurs
            map_attribute :maxOccurs, to: :max_occurs
          end
        end

        # XSD 1.1 §3.13.2: xs:alternative may carry an inline type
        # definition instead of a type reference; the upstream model
        # does not map those children.
        class Alternative < Base
          attribute :complex_type, :complex_type
          attribute :simple_type, :simple_type

          xml do
            map_element :complexType, to: :complex_type
            map_element :simpleType, to: :simple_type
          end
        end
        UninitializedGuard.guard(Alternative, :complex_type, :simple_type)

        # XSD 1.1 §3.13.2: schema documents may set a default XPath
        # namespace for conditional-type-assignment tests.
        class Schema < Base
          attribute :xpath_default_namespace, :string

          xml do
            map_attribute :xpathDefaultNamespace,
                          to: :xpath_default_namespace
          end
        end
        UninitializedGuard.guard(Schema, :xpath_default_namespace)

        # XSD 1.1 §3.2.4: inheritable attributes flow to descendant
        # elements; the upstream model does not map the flag.
        class Attribute < Base
          attribute :inheritable, :string

          xml do
            map_attribute :inheritable, to: :inheritable
          end
        end
        UninitializedGuard.guard(Attribute, :inheritable)

        # XSD 1.1 §4.2: assertions can be conditionally included via
        # the vc: attributes (vc001/vc024); the upstream model does not
        # map them on xs:assert.
        class Assert < Base
          include VcConditionalAttributes

          xml do
            map_vc_attributes
          end
        end
      end
    end
  end
end

module Lutaml
  module Xml
    module Schema
      module Xsd
        # Decode BOM-encoded schema documents and expand internal DTD
        # entities for every parse (including nested include/import
        # documents loaded by the model layer).
        module ParsePreprocessing
          def parse(xsd, **kwargs)
            super(Lutaml::Xsd::XmlEncoding.decode(xsd), **kwargs)
          end
        end

        class << self
          prepend ParsePreprocessing
        end
      end
    end
  end
end
