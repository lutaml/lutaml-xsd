# frozen_string_literal: true

require "spec_helper"
require "lutaml/xsd"
require "lutaml/xsd/model_exporter"

RSpec.describe Lutaml::Xsd::ModelExporter do
  let(:xsd_source) do
    <<~XSD
      <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema"
                 xmlns:tns="http://example.com/test"
                 targetNamespace="http://example.com/test"
                 elementFormDefault="qualified">
        <xs:element name="person" type="tns:t_person"/>
        <xs:element name="personList">
          <xs:complexType>
            <xs:sequence>
              <xs:element name="person" type="tns:t_person" maxOccurs="unbounded"/>
            </xs:sequence>
          </xs:complexType>
        </xs:element>
        <xs:complexType name="t_person">
          <xs:sequence>
            <xs:element name="name" type="xs:string"/>
            <xs:element name="age" type="xs:integer" minOccurs="0"/>
            <xs:element name="email" type="xs:string" maxOccurs="unbounded" minOccurs="0"/>
            <xs:element name="status">
              <xs:simpleType>
                <xs:restriction base="xs:string">
                  <xs:enumeration value="active"/>
                  <xs:enumeration value="inactive"/>
                </xs:restriction>
              </xs:simpleType>
            </xs:element>
            <xs:element name="address" minOccurs="0">
              <xs:complexType>
                <xs:sequence>
                  <xs:element name="city" type="xs:string"/>
                </xs:sequence>
              </xs:complexType>
            </xs:element>
          </xs:sequence>
          <xs:attribute name="id" type="xs:string" use="required"/>
          <xs:attribute name="mode" type="xs:string" fixed="auto"/>
        </xs:complexType>
        <xs:simpleType name="level">
          <xs:restriction base="xs:string">
            <xs:enumeration value="low"/>
            <xs:enumeration value="high"/>
          </xs:restriction>
        </xs:simpleType>
        <xs:complexType name="t_person_ext">
          <xs:complexContent>
            <xs:extension base="tns:t_person">
              <xs:sequence>
                <xs:element name="level" type="tns:level" minOccurs="0"/>
              </xs:sequence>
            </xs:extension>
          </xs:complexContent>
        </xs:complexType>
        <xs:group name="core">
          <xs:sequence>
            <xs:element name="g" type="xs:string"/>
          </xs:sequence>
        </xs:group>
        <xs:attributeGroup name="attrs">
          <xs:attribute name="ga" type="xs:boolean"/>
        </xs:attributeGroup>
        <xs:complexType name="t_grouped">
          <xs:sequence>
            <xs:group ref="tns:core"/>
          </xs:sequence>
          <xs:attributeGroup ref="tns:attrs"/>
        </xs:complexType>
      </xs:schema>
    XSD
  end

  let(:schema) { Lutaml::Xml::Schema::Xsd.parse(xsd_source) }
  let(:repository) do
    Class.new(Lutaml::Xsd::SchemaRepository) do
      def initialize(schemas)
        super()
        @fixture_schemas = schemas
        @owned_schemas = schemas
      end

      def all_schemas
        @fixture_schemas
      end
    end.new({ "test.xsd" => schema })
  end

  subject(:exporter) { described_class.new(repository) }

  it "emits one Ruby file per target namespace" do
    files = exporter.export

    expect(files.keys).to eq(["test.rb"])
    expect(files["test.rb"]).to include("module GeneratedModels")
    expect(files["test.rb"]).to include("module Test")
  end

  it "generates a class per named complex type and global element" do
    source = exporter.export["test.rb"]

    expect(source).to include("class TPerson < Lutaml::Model::Serializable")
    expect(source).to include("class TPersonExt < Lutaml::Model::Serializable")
    expect(source).to include("class TGrouped < Lutaml::Model::Serializable")
    expect(source).to include("class Person < Lutaml::Model::Serializable")
    expect(source).to include("class PersonList < Lutaml::Model::Serializable")
  end

  it "maps builtin types, occurrences and enumerations" do
    source = exporter.export["test.rb"]

    expect(source).to include("attribute :name, :string")
    expect(source).to include("attribute :age, :integer")
    expect(source).to include("attribute :email, :string, collection: true")
    expect(source).to include(
      'attribute :status, :string, values: ["active", "inactive"]',
    )
    expect(source).to include(
      "attribute :address, \"::GeneratedModels::Test::TPersonAddress\"",
    )
    expect(source).to include('map_element "name", to: :name')
    expect(source).to include('map_attribute "id", to: :id')
  end

  it "flattens complexContent extensions and group references" do
    source = exporter.export["test.rb"]

    ext = source[/class TPersonExt.*?\n    end/m]
    expect(ext).to include("attribute :name, :string")
    expect(ext).to include('attribute :level, :string, values: ["low", "high"]')

    grouped = source[/class TGrouped.*?\n    end/m]
    expect(grouped).to include("attribute :g, :string")
    expect(grouped).to include("attribute :ga, :boolean")
  end

  it "creates inline complex type classes and element root mappings" do
    source = exporter.export["test.rb"]

    expect(source).to include("class TPersonAddress < Lutaml::Model::Serializable")
    expect(source).to include("attribute :city, :string")
    expect(source).to include(
      "attribute :person, \"::GeneratedModels::Test::TPerson\", collection: true",
    )
    expect(source).to include('root "personList"')
    expect(source).to include('root "person"')
    expect(source).to include("class Namespace < Lutaml::Xml::W3c::XmlNamespace")
    expect(source).to include('uri "http://example.com/test"')
  end

  it "generates syntactically valid Ruby" do
    source = exporter.export["test.rb"]

    expect { RubyVM::InstructionSequence.compile(source) }.not_to raise_error
  end

  it "loads the generated Ruby and instantiates a model" do
    source = exporter.export["test.rb"]
    Dir.mktmpdir do |dir|
      path = File.join(dir, "test.rb")
      File.write(path, source)
      load path
    end

    person = GeneratedModels::Test::Person.new(name: "Ada", id: "1")

    expect(person.name).to eq("Ada")
    expect(person.id).to eq("1")
  end

  it "matches the pinned golden export" do
    golden = File.read(
      File.join(__dir__, "..", "..", "fixtures", "model_export_golden",
                "test.rb"),
    )
    expect(exporter.export["test.rb"]).to eq(golden)
  end
end
