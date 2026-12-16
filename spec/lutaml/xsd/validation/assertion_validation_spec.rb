# frozen_string_literal: true

require "spec_helper"
require "lutaml/xsd"
require "lutaml/xsd/validation/validation_job"
require "lutaml/xsd/validation/rule_registry"
require "lutaml/xsd/validation/schema_definition_resolver"

RSpec.describe "assertion validation" do
  let(:config) do
    Lutaml::Xsd::Validation::ValidationConfiguration.new(
      "validation" => {
        "schema_version" => "1.1",
        "features" => { "engine_validation" => false },
      },
    )
  end

  def validation_result(xsd_source, xml)
    schema = Lutaml::Xml::Schema::Xsd.parse(xsd_source, location: "spec.xsd")
    repository = Class.new(Lutaml::Xsd::SchemaRepository) do
      def initialize(schemas)
        super()
        @fixture_schemas = schemas
      end

      def all_schemas
        @fixture_schemas
      end

      def source_path_for(_schema)
        nil
      end
    end.new({ schema.target_namespace.to_s => schema })
    Lutaml::Xsd::Validation::ValidationJob.new(
      xml_content: xml,
      repository: repository,
      rule_registry: Lutaml::Xsd::Validation::RuleRegistry.default(config),
      config: config,
    ).execute
  end

  let(:document_function_schema) do
    <<~XSD
      <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema"
                 elementFormDefault="qualified">
        <xs:element name="temp">
          <xs:complexType>
            <xs:simpleContent>
              <xs:restriction base="datedEvent">
                <xs:assert test="./@event = doc('list.xml')//event/@name"/>
              </xs:restriction>
            </xs:simpleContent>
          </xs:complexType>
        </xs:element>
        <xs:complexType name="datedEvent">
          <xs:simpleContent>
            <xs:extension base="xs:date">
              <xs:attribute name="event" use="required" type="xs:string"/>
            </xs:extension>
          </xs:simpleContent>
        </xs:complexType>
      </xs:schema>
    XSD
  end

  it "rejects elements whose assertion calls an external-document function" do
    result = validation_result(
      document_function_schema,
      '<temp event="birth">2008-07-01</temp>',
    )

    expect(result.valid?).to be(false)
    expect(result.errors.map(&:code))
      .to include("assertion_document_function_unavailable")
  end

  let(:plain_assertion_schema) do
    <<~XSD
      <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
        <xs:element name="temp">
          <xs:complexType>
            <xs:simpleContent>
              <xs:restriction base="xs:int">
                <xs:assert test=". gt 0"/>
              </xs:restriction>
            </xs:simpleContent>
          </xs:complexType>
        </xs:element>
      </xs:schema>
    XSD
  end

  it "leaves assertions without external-document calls alone" do
    result = validation_result(plain_assertion_schema, "<temp>5</temp>")

    expect(result.valid?).to be(true)
  end

  it "collects assertions across simple-content restrictions" do
    schema = Lutaml::Xml::Schema::Xsd.parse(
      document_function_schema, location: "spec.xsd"
    )
    declaration = schema.element.find { |e| e.name == "temp" }
    repository = Class.new(Lutaml::Xsd::SchemaRepository) do
      def initialize(schemas)
        super()
        @fixture_schemas = schemas
      end

      def all_schemas
        @fixture_schemas
      end
    end.new({ schema.target_namespace.to_s => schema })
    resolver =
      Lutaml::Xsd::Validation::SchemaDefinitionResolver.new(repository)

    assertions = resolver.assertions_for_declaration(declaration)

    expect(assertions.length).to eq(1)
    expect(assertions.first.test).to include("doc(")
  end

  it "collects assertions from list item types and attribute types" do
    schema = Lutaml::Xml::Schema::Xsd.parse(
      <<~XSD, location: "spec.xsd"
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
          <xs:element name="Example">
            <xs:complexType>
              <xs:attribute name="attr">
                <xs:simpleType>
                  <xs:list itemType="MYDATE"/>
                </xs:simpleType>
              </xs:attribute>
            </xs:complexType>
          </xs:element>
          <xs:simpleType name="MYDATE">
            <xs:restriction base="xs:date">
              <xs:assertion test="$value gt current-date()"/>
            </xs:restriction>
          </xs:simpleType>
        </xs:schema>
      XSD
    )
    declaration = schema.element.find { |e| e.name == "Example" }
    repository = Class.new(Lutaml::Xsd::SchemaRepository) do
      def initialize(schemas)
        super()
        @fixture_schemas = schemas
      end

      def all_schemas
        @fixture_schemas
      end
    end.new({ schema.target_namespace.to_s => schema })
    resolver =
      Lutaml::Xsd::Validation::SchemaDefinitionResolver.new(repository)

    assertions = resolver.assertions_for_declaration(declaration)

    expect(assertions.map(&:test)).to eq(["$value gt current-date()"])
  end

  it "reports no assertions for a fixed-valued union-typed element" do
    schema = Lutaml::Xml::Schema::Xsd.parse(
      <<~XSD, location: "spec.xsd"
        <xsd:schema xmlns:xsd="http://www.w3.org/2001/XMLSchema">
          <xsd:element name="root" fixed="a b">
            <xsd:simpleType>
              <xsd:union memberTypes="xsd:gYearMonth xsd:NMTOKENS xsd:long"/>
            </xsd:simpleType>
          </xsd:element>
        </xsd:schema>
      XSD
    )
    declaration = schema.element.find { |e| e.name == "root" }
    repository = Class.new(Lutaml::Xsd::SchemaRepository) do
      def initialize(schemas)
        super()
        @fixture_schemas = schemas
      end

      def all_schemas
        @fixture_schemas
      end
    end.new({ schema.target_namespace.to_s => schema })
    resolver =
      Lutaml::Xsd::Validation::SchemaDefinitionResolver.new(repository)

    expect(resolver.assertions_for_declaration(declaration)).to be_empty
  end
end
