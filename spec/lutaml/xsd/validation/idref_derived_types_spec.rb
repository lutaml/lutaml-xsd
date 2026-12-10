# frozen_string_literal: true

require "spec_helper"
require "lutaml/xsd"
require "lutaml/xsd/validation/validator"

# The ID/IDREF resolution over DERIVED simple types (IBM s3_3_4
# family): a restriction of xs:ID, a list of xs:ID, a union containing
# xs:ID and a simpleContent extension over any of these all place IDs
# in the document's ID table — classified per token, the union's
# first-matching member deciding (s3_3_4ii15).
RSpec.describe "ID/IDREF over derived simple types" do
  let(:config) do
    {
      "validation" => {
        "schema_version" => "1.1",
        "features" => { "engine_validation" => false },
      },
    }
  end

  def validator_for(xsd_source)
    schema = Lutaml::Xml::Schema::Xsd.parse(xsd_source, location: "spec.xsd")
    repository = Class.new(Lutaml::Xsd::SchemaRepository) do
      def initialize(schemas)
        super()
        @fixture_schemas = schemas
      end

      def all_schemas
        @fixture_schemas
      end
    end.new({ schema.target_namespace.to_s => schema })
    Lutaml::Xsd::Validation::Validator.new(repository, config: config)
  end

  it "collects an element-content ID through a restriction of xs:ID" do
    xsd = <<~XSD
      <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
        <xs:element name="root">
          <xs:complexType>
            <xs:sequence>
              <xs:element name="a" type="restrict" fixed="ads"/>
              <xs:element name="b" type="xs:IDREF"/>
            </xs:sequence>
          </xs:complexType>
        </xs:element>
        <xs:simpleType name="restrict">
          <xs:restriction base="xs:ID">
            <xs:enumeration value="ads"/>
          </xs:restriction>
        </xs:simpleType>
      </xs:schema>
    XSD

    result = validator_for(xsd).validate("<root><a>ads</a><b>ads</b></root>")

    expect(result.valid?).to be(true)
  end

  it "collects a list of IDs from simpleContent extension content" do
    xsd = <<~XSD
      <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
        <xs:element name="root">
          <xs:complexType>
            <xs:simpleContent>
              <xs:extension base="listOfIDs">
                <xs:attribute name="idref" type="xs:IDREF"/>
              </xs:extension>
            </xs:simpleContent>
          </xs:complexType>
        </xs:element>
        <xs:simpleType name="listOfIDs">
          <xs:list itemType="xs:ID"/>
        </xs:simpleType>
      </xs:schema>
    XSD

    result = validator_for(xsd).validate(
      '<root idref="b2">b1 b2 b3</root>',
    )

    expect(result.valid?).to be(true)
  end

  it "classifies union values by the first matching member" do
    xsd = <<~XSD
      <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
        <xs:element name="root">
          <xs:complexType>
            <xs:sequence>
              <xs:element name="union_of_ids" type="unionOfIDs"
                          maxOccurs="unbounded"/>
              <xs:element name="idref" type="xs:IDREF"
                          maxOccurs="unbounded"/>
            </xs:sequence>
          </xs:complexType>
        </xs:element>
        <xs:simpleType name="unionOfIDs">
          <xs:union memberTypes="xs:integer xs:boolean xs:ID"/>
        </xs:simpleType>
      </xs:schema>
    XSD

    # 'abc' is read as the ID member; 'true' as boolean — an idref to
    # it does not resolve.
    invalid = validator_for(xsd).validate(
      "<root><union_of_ids>123</union_of_ids>" \
      "<union_of_ids>true</union_of_ids>" \
      "<union_of_ids>abc</union_of_ids>" \
      "<union_of_ids>false</union_of_ids>" \
      "<idref>true</idref></root>",
    )
    expect(invalid.valid?).to be(false)

    valid = validator_for(xsd).validate(
      "<root><union_of_ids>abc</union_of_ids>" \
      "<idref>abc</idref></root>",
    )
    expect(valid.valid?).to be(true)
  end

  it "takes an ID-bearing element's default as its value" do
    xsd = <<~XSD
      <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
        <xs:element name="root">
          <xs:complexType>
            <xs:sequence>
              <xs:element name="union_of_ids" type="unionOfIDs"
                          default="asd"/>
              <xs:element name="idref" type="xs:IDREF"/>
            </xs:sequence>
          </xs:complexType>
        </xs:element>
        <xs:simpleType name="unionOfIDs">
          <xs:union memberTypes="xs:integer xs:boolean xs:ID"/>
        </xs:simpleType>
      </xs:schema>
    XSD

    result = validator_for(xsd).validate(
      "<root><union_of_ids></union_of_ids><idref>asd</idref></root>",
    )

    expect(result.valid?).to be(true)
  end

  it "collects attribute IDs along the extension chain" do
    xsd = <<~XSD
      <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
        <xs:complexType name="ids">
          <xs:attribute name="id1" type="xs:ID"/>
          <xs:attribute name="id2" type="xs:ID"/>
        </xs:complexType>
        <xs:element name="root">
          <xs:complexType>
            <xs:sequence>
              <xs:element name="multiple_ids">
                <xs:complexType>
                  <xs:simpleContent>
                    <xs:extension base="ids">
                      <xs:attribute name="idref1" type="xs:IDREF"/>
                      <xs:attribute name="idref2" type="xs:IDREF"/>
                    </xs:extension>
                  </xs:simpleContent>
                </xs:complexType>
              </xs:element>
            </xs:sequence>
          </xs:complexType>
        </xs:element>
      </xs:schema>
    XSD

    result = validator_for(xsd).validate(
      '<root><multiple_ids id1="one" id2="two" idref1="two" ' \
      'idref2="one">x</multiple_ids></root>',
    )

    expect(result.valid?).to be(true)
  end

  it "collapses whitespace for the token-derived builtins" do
    xsd = <<~XSD
      <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
        <xs:element name="root">
          <xs:complexType>
            <xs:sequence>
              <xs:element name="a" type="xs:ID"/>
              <xs:element name="b" type="xs:ENTITY"/>
            </xs:sequence>
          </xs:complexType>
        </xs:element>
      </xs:schema>
    XSD

    result = validator_for(xsd).validate(
      "<root><a> ads </a><b> qwe </b></root>",
    )

    expect(result.valid?).to be(true)
  end
end
