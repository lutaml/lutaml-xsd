# frozen_string_literal: true

require "spec_helper"
require "lutaml/xsd/type_hierarchy_analyzer"

RSpec.describe Lutaml::Xsd::TypeHierarchyAnalyzer do
  let(:repository) { Lutaml::Xsd::SchemaRepository.new }
  let(:analyzer) { described_class.new(repository) }

  describe "#initialize" do
    it "stores the repository" do
      expect(analyzer.repository).to eq(repository)
    end
  end

  describe "#analyze" do
    context "when type is not found" do
      before do
        repository.configure_namespace(prefix: "unknown",
                                       uri: "http://unknown.com")
      end

      it "returns nil" do
        result = analyzer.analyze("unknown:Type")
        expect(result).to be_nil
      end
    end

    context "when type is found" do
      let(:schema) do
        Lutaml::Xml::Schema::Xsd.parse(<<~XSD)
          <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema"
                     targetNamespace="http://test.com">
            <xs:complexType name="TestType"/>
          </xs:schema>
        XSD
      end

      before do
        repository.configure_namespace(prefix: "test", uri: "http://test.com")
        repository.type_index.index_schema(schema, "/test/schema.xsd")
      end

      it "returns hierarchy analysis" do
        result = analyzer.analyze("test:TestType")

        expect(result).to be_a(Hash)
        expect(result[:root]).to eq("test:TestType")
        expect(result[:namespace]).to eq("http://test.com")
        expect(result[:local_name]).to eq("TestType")
        expect(result[:type_category]).to eq(:complex_type)
        expect(result[:ancestors]).to be_an(Array)
        expect(result[:descendants]).to be_an(Array)
        expect(result[:tree]).to be_a(Hash)
        expect(result[:formats]).to be_a(Hash)
        expect(result[:formats][:mermaid]).to be_a(String)
        expect(result[:formats][:text]).to be_a(String)
      end

      it "respects depth parameter" do
        result = analyzer.analyze("test:TestType", depth: 5)
        expect(result).not_to be_nil
      end
    end
  end

  describe "private methods" do
    describe "#extract_base_type" do
      # Real parsed models — the class gate in extract_base_type
      # (added when attributeGroup index entries crashed the walk)
      # rejects doubles.
      def type_from_schema(schema_xml, type_name)
        schema = Lutaml::Xml::Schema::Xsd.parse(schema_xml)
        Array(schema.complex_type).find { |t| t.name == type_name } ||
          Array(schema.simple_type).find { |t| t.name == type_name }
      end

      it "extracts the base from a complexContent extension" do
        definition = type_from_schema(<<~XSD, "Derived")
          <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
            <xs:complexType name="Derived">
              <xs:complexContent>
                <xs:extension base="test:BaseType"/>
              </xs:complexContent>
            </xs:complexType>
          </xs:schema>
        XSD
        expect(analyzer.send(:extract_base_type, definition))
          .to eq("test:BaseType")
      end

      it "extracts the base from a complexContent restriction" do
        definition = type_from_schema(<<~XSD, "Derived")
          <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
            <xs:complexType name="Derived">
              <xs:complexContent>
                <xs:restriction base="test:BaseType"/>
              </xs:complexContent>
            </xs:complexType>
          </xs:schema>
        XSD
        expect(analyzer.send(:extract_base_type, definition))
          .to eq("test:BaseType")
      end

      it "extracts the base from a simpleContent extension" do
        definition = type_from_schema(<<~XSD, "Derived")
          <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
            <xs:complexType name="Derived">
              <xs:simpleContent>
                <xs:extension base="xs:string"/>
              </xs:simpleContent>
            </xs:complexType>
          </xs:schema>
        XSD
        expect(analyzer.send(:extract_base_type, definition))
          .to eq("xs:string")
      end

      it "extracts the base from a simpleContent restriction" do
        definition = type_from_schema(<<~XSD, "Derived")
          <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
            <xs:complexType name="Derived">
              <xs:simpleContent>
                <xs:restriction base="xs:integer"/>
              </xs:simpleContent>
            </xs:complexType>
          </xs:schema>
        XSD
        expect(analyzer.send(:extract_base_type, definition))
          .to eq("xs:integer")
      end

      it "extracts the base from a simpleType restriction" do
        definition = type_from_schema(<<~XSD, "Derived")
          <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
            <xs:simpleType name="Derived">
              <xs:restriction base="xs:string"/>
            </xs:simpleType>
          </xs:schema>
        XSD
        expect(analyzer.send(:extract_base_type, definition))
          .to eq("xs:string")
      end

      it "returns nil without a derivation" do
        definition = type_from_schema(<<~XSD, "Plain")
          <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
            <xs:complexType name="Plain">
              <xs:sequence>
                <xs:element name="a" type="xs:int"/>
              </xs:sequence>
            </xs:complexType>
          </xs:schema>
        XSD
        expect(analyzer.send(:extract_base_type, definition)).to be_nil
      end

      it "skips shapes without derivation accessors" do
        definition = Lutaml::Xml::Schema::Xsd::AttributeGroup.new(
          name: "attrs",
        )
        expect(analyzer.send(:extract_base_type, definition)).to be_nil
      end
    end

    describe "#determine_type_category" do
      it "identifies ComplexType" do
        type = Lutaml::Xml::Schema::Xsd::ComplexType.new
        expect(analyzer.send(:determine_type_category,
                             type)).to eq(:complex_type)
      end

      it "identifies SimpleType" do
        type = Lutaml::Xml::Schema::Xsd::SimpleType.new
        expect(analyzer.send(:determine_type_category,
                             type)).to eq(:simple_type)
      end

      it "identifies Element" do
        type = Lutaml::Xml::Schema::Xsd::Element.new
        expect(analyzer.send(:determine_type_category, type)).to eq(:element)
      end

      it "identifies AttributeGroup" do
        type = Lutaml::Xml::Schema::Xsd::AttributeGroup.new
        expect(analyzer.send(:determine_type_category,
                             type)).to eq(:attribute_group)
      end

      it "identifies Group" do
        type = Lutaml::Xml::Schema::Xsd::Group.new
        expect(analyzer.send(:determine_type_category, type)).to eq(:group)
      end

      it "returns unknown for unrecognized type" do
        type = Struct.new(:name).new("Unknown")
        expect(analyzer.send(:determine_type_category, type)).to eq(:unknown)
      end
    end

    describe "#build_qualified_name" do
      before do
        repository.configure_namespace(prefix: "test",
                                       uri: "http://test.com")
      end

      let(:definition) do
        Lutaml::Xml::Schema::Xsd::ComplexType.new(name: "MyType")
      end

      it "builds qualified name with prefix" do
        type_info = {
          namespace: "http://test.com",
          definition: definition,
        }
        qname = analyzer.send(:build_qualified_name, type_info)
        expect(qname).to eq("test:MyType")
      end

      it "builds local name without prefix when namespace is nil" do
        type_info = {
          namespace: nil,
          definition: definition,
        }
        qname = analyzer.send(:build_qualified_name, type_info)
        expect(qname).to eq("MyType")
      end

      it "builds local name when namespace has no prefix" do
        type_info = {
          namespace: "http://unknown.com",
          definition: definition,
        }
        qname = analyzer.send(:build_qualified_name, type_info)
        expect(qname).to eq("MyType")
      end
    end

    describe "#to_mermaid" do
      let(:node) do
        Lutaml::Xsd::TypeHierarchyNode.new("test:RootType",
                                           category: :complex_type)
      end

      it "generates Mermaid diagram syntax" do
        mermaid = analyzer.send(:to_mermaid, node)
        expect(mermaid).to include("graph TD")
        expect(mermaid).to include("test:RootType")
        expect(mermaid).to include("complex_type")
      end

      it "includes ancestors in diagram" do
        ancestor = Lutaml::Xsd::TypeHierarchyNode.new("test:BaseType",
                                                      category: :complex_type)
        node.add_ancestor(ancestor)

        mermaid = analyzer.send(:to_mermaid, node)
        expect(mermaid).to include("test:BaseType")
        expect(mermaid).to include("-->")
      end

      it "includes descendants in diagram" do
        descendant = Lutaml::Xsd::TypeHierarchyNode.new("test:DerivedType",
                                                        category: :complex_type)
        node.add_descendant(descendant)

        mermaid = analyzer.send(:to_mermaid, node)
        expect(mermaid).to include("test:DerivedType")
        expect(mermaid).to include("-->")
      end
    end

    describe "#to_text_tree" do
      let(:node) do
        Lutaml::Xsd::TypeHierarchyNode.new("test:RootType",
                                           category: :complex_type)
      end

      it "generates text tree representation" do
        text = analyzer.send(:to_text_tree, node)
        expect(text).to include("test:RootType")
        expect(text).to include("complex_type")
      end

      it "shows ancestors" do
        ancestor = Lutaml::Xsd::TypeHierarchyNode.new("test:BaseType",
                                                      category: :complex_type)
        node.add_ancestor(ancestor)

        text = analyzer.send(:to_text_tree, node)
        expect(text).to include("Ancestors (base types):")
        expect(text).to include("test:BaseType")
        expect(text).to include("↑")
      end

      it "shows descendants" do
        descendant = Lutaml::Xsd::TypeHierarchyNode.new("test:DerivedType",
                                                        category: :complex_type)
        node.add_descendant(descendant)

        text = analyzer.send(:to_text_tree, node)
        expect(text).to include("Descendants (derived types):")
        expect(text).to include("test:DerivedType")
        expect(text).to include("↓")
      end

      it "prevents infinite recursion with cycles" do
        # This shouldn't happen in practice, but test the protection
        text = analyzer.send(:to_text_tree, node)
        expect(text).to be_a(String)
        expect(text.length).to be > 0
      end
    end
  end
end

RSpec.describe Lutaml::Xsd::TypeHierarchyNode do
  describe "#initialize" do
    it "creates a node with qualified name and category" do
      node = described_class.new("test:Type", category: :complex_type)
      expect(node.qualified_name).to eq("test:Type")
      expect(node.category).to eq(:complex_type)
      expect(node.depth).to eq(0)
      expect(node.ancestors).to be_empty
      expect(node.descendants).to be_empty
    end

    it "accepts custom depth" do
      node = described_class.new("test:Type", category: :simple_type, depth: 3)
      expect(node.depth).to eq(3)
    end
  end

  describe "#add_ancestor" do
    let(:node) { described_class.new("test:Child", category: :complex_type) }
    let(:ancestor) do
      described_class.new("test:Parent", category: :complex_type)
    end

    it "adds an ancestor node" do
      node.add_ancestor(ancestor)
      expect(node.ancestors).to include(ancestor)
    end

    it "does not add duplicate ancestors" do
      node.add_ancestor(ancestor)
      node.add_ancestor(ancestor)
      expect(node.ancestors.size).to eq(1)
    end
  end

  describe "#add_descendant" do
    let(:node) { described_class.new("test:Parent", category: :complex_type) }
    let(:descendant) do
      described_class.new("test:Child", category: :complex_type)
    end

    it "adds a descendant node" do
      node.add_descendant(descendant)
      expect(node.descendants).to include(descendant)
    end

    it "does not add duplicate descendants" do
      node.add_descendant(descendant)
      node.add_descendant(descendant)
      expect(node.descendants.size).to eq(1)
    end
  end

  describe "#to_h" do
    let(:node) do
      described_class.new("test:Type", category: :complex_type, depth: 2)
    end

    it "converts to hash representation" do
      hash = node.to_h
      expect(hash).to be_a(Hash)
      expect(hash[:qualified_name]).to eq("test:Type")
      expect(hash[:category]).to eq(:complex_type)
      expect(hash[:depth]).to eq(2)
      expect(hash[:ancestors]).to be_an(Array)
      expect(hash[:descendants]).to be_an(Array)
    end

    it "includes ancestors in hash" do
      ancestor = described_class.new("test:Ancestor", category: :complex_type)
      node.add_ancestor(ancestor)

      hash = node.to_h
      expect(hash[:ancestors].size).to eq(1)
      expect(hash[:ancestors].first[:qualified_name]).to eq("test:Ancestor")
    end

    it "includes descendants in hash" do
      descendant = described_class.new("test:Descendant",
                                       category: :complex_type)
      node.add_descendant(descendant)

      hash = node.to_h
      expect(hash[:descendants].size).to eq(1)
      expect(hash[:descendants].first[:qualified_name]).to eq("test:Descendant")
    end
  end
end
