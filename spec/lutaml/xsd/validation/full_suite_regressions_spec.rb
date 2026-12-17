# frozen_string_literal: true

require "spec_helper"
require "lutaml/xsd"
require "lutaml/xsd/validation/validation_job"
require "lutaml/xsd/validation/rule_registry"

RSpec.describe "full-suite conformance fixes" do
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

  it "resolves xsi:type through the instance namespace bindings" do
    xsd = <<~XSD
      <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema"
                 targetNamespace="urn:test"
                 elementFormDefault="qualified">
        <xs:complexType name="T">
          <xs:sequence>
            <xs:element name="a" type="xs:string"/>
          </xs:sequence>
        </xs:complexType>
      </xs:schema>
    XSD
    valid = '<t xmlns="urn:test" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" ' \
            'xsi:type="T"><a>x</a></t>'
    unqualified = '<t xmlns:t="urn:test" ' \
                  'xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" ' \
                  'xsi:type="T"><a>x</a></t>'

    expect(validation_result(xsd, valid).valid?).to be(true)
    expect(validation_result(xsd, unqualified).valid?).to be(false)
  end

  it "follows simpleContent restriction/extension base chains" do
    xsd = <<~XSD
      <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
        <xs:element name="root" type="R"/>
        <xs:complexType name="R">
          <xs:simpleContent>
            <xs:restriction base="B"/>
          </xs:simpleContent>
        </xs:complexType>
        <xs:complexType name="B">
          <xs:simpleContent>
            <xs:extension base="xs:int"/>
          </xs:simpleContent>
        </xs:complexType>
      </xs:schema>
    XSD

    expect(validation_result(xsd, "<root>1</root>").valid?).to be(true)
    expect(validation_result(xsd, "<root>b</root>").valid?).to be(false)
  end

  it "compares identity values in the decimal value space" do
    xsd = <<~XSD
      <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
        <xs:element name="root">
          <xs:complexType>
            <xs:sequence>
              <xs:element name="key" type="xs:decimal"
                          maxOccurs="unbounded"/>
            </xs:sequence>
          </xs:complexType>
          <xs:key name="k">
            <xs:selector xpath="key"/>
            <xs:field xpath="."/>
          </xs:key>
        </xs:element>
      </xs:schema>
    XSD

    expect(validation_result(xsd, "<root><key>5</key><key>5.0</key></root>")
      .valid?).to be(false)
    expect(validation_result(xsd, "<root><key>+0</key><key>-0</key></root>")
      .valid?).to be(false)
  end

  it "expands internal DTD entities in XmlEncoding.decode" do
    xml = <<~XML
      <!DOCTYPE x [<!ENTITY a "hello"><!ENTITY b "(&a; world)">]>
      <x>&b;</x>
    XML

    expect(Lutaml::Xsd::XmlEncoding.decode(xml)).to include("(hello world)")
  end
end
