# frozen_string_literal: true

require "spec_helper"
require "lutaml/xsd"
require "lutaml/xsd/validation/validation_job"
require "lutaml/xsd/validation/rule_registry"

# XSD 1.1 §3.13.3 conditional type assignment: the matching
# xs:alternative's type replaces the declared type for assessment.
RSpec.describe "conditional type assignment" do
  let(:config) do
    Lutaml::Xsd::Validation::ValidationConfiguration.new(
      "validation" => {
        "schema_version" => "1.1",
        "features" => { "engine_validation" => false },
      },
    )
  end

  def validation_result(xsd_source, xml, base_uri: nil)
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
      document_base_uri: base_uri,
    ).execute
  end

  let(:prefixed_attribute_schema) do
    <<~XSD
      <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema"
                 targetNamespace="http://cta.example/"
                 xmlns:c="http://cta.example/"
                 elementFormDefault="qualified"
                 attributeFormDefault="qualified">
        <xs:complexType name="base">
          <xs:sequence>
            <xs:element name="e" minOccurs="0" maxOccurs="unbounded"
                        type="xs:decimal"/>
          </xs:sequence>
          <xs:attribute name="min" type="xs:int"/>
        </xs:complexType>
        <xs:complexType name="required">
          <xs:complexContent>
            <xs:restriction base="c:base">
              <xs:sequence>
                <xs:element name="e" minOccurs="1" maxOccurs="unbounded"
                            type="xs:decimal"/>
              </xs:sequence>
            </xs:restriction>
          </xs:complexContent>
        </xs:complexType>
        <xs:element name="message" type="c:base">
          <xs:alternative test="@c:min=1" type="c:required"/>
        </xs:element>
      </xs:schema>
    XSD
  end

  it "selects an alternative by a namespace-prefixed attribute test" do
    xml = '<message xmlns="http://cta.example/" xmlns:c="http://cta.example/" ' \
          'c:min="1"></message>'

    expect(validation_result(prefixed_attribute_schema, xml).valid?)
      .to be(false)
  end

  it "keeps the declared type when no alternative test matches" do
    xml = '<message xmlns="http://cta.example/" xmlns:c="http://cta.example/" ' \
          'c:min="0"></message>'

    expect(validation_result(prefixed_attribute_schema, xml).valid?)
      .to be(true)
  end

  let(:xpath_default_namespace_schema) do
    <<~XSD
      <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema"
                 targetNamespace="http://cta.example/"
                 xmlns:c="http://cta.example/"
                 elementFormDefault="qualified">
        <xs:complexType name="base">
          <xs:sequence>
            <xs:element name="e" minOccurs="0" type="xs:decimal"/>
          </xs:sequence>
        </xs:complexType>
        <xs:complexType name="required">
          <xs:complexContent>
            <xs:restriction base="c:base">
              <xs:sequence>
                <xs:element name="e" minOccurs="1" type="xs:decimal"/>
              </xs:sequence>
            </xs:restriction>
          </xs:complexContent>
        </xs:complexType>
        <xs:element name="message" type="c:base">
          <xs:alternative test="self::message" type="c:required"
                          xpathDefaultNamespace="##targetNamespace"/>
        </xs:element>
      </xs:schema>
    XSD
  end

  it "applies xpathDefaultNamespace to unprefixed element name tests" do
    xml = '<message xmlns="http://cta.example/"></message>'

    expect(validation_result(xpath_default_namespace_schema, xml).valid?)
      .to be(false)
  end

  let(:inline_alternative_schema) do
    <<~XSD
      <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
        <xs:element name="Example">
          <xs:complexType>
            <xs:sequence>
              <xs:element name="Publication" type="PublicationType"
                          maxOccurs="unbounded">
                <xs:alternative test="@kind = 'book'">
                  <xs:complexType>
                    <xs:complexContent>
                      <xs:extension base="PublicationType">
                        <xs:sequence>
                          <xs:element name="ISBN" type="xs:string"/>
                        </xs:sequence>
                      </xs:extension>
                    </xs:complexContent>
                  </xs:complexType>
                </xs:alternative>
              </xs:element>
            </xs:sequence>
          </xs:complexType>
        </xs:element>
        <xs:complexType name="PublicationType">
          <xs:sequence>
            <xs:element name="Title" type="xs:string"/>
          </xs:sequence>
          <xs:attribute name="kind" type="xs:string"/>
        </xs:complexType>
      </xs:schema>
    XSD
  end

  it "uses an inline complexType alternative for the matched element" do
    valid_xml = "<Example><Publication kind=\"book\">" \
                "<Title>T</Title><ISBN>123</ISBN></Publication></Example>"
    invalid_xml = "<Example><Publication kind=\"magazine\">" \
                  "<Title>T</Title><ISBN>123</ISBN></Publication></Example>"

    expect(validation_result(inline_alternative_schema, valid_xml).valid?)
      .to be(true)
    expect(validation_result(inline_alternative_schema, invalid_xml).valid?)
      .to be(false)
  end

  let(:resolve_qname_schema) do
    <<~XSD
      <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema"
                 elementFormDefault="qualified">
        <xs:complexType name="messageType">
          <xs:sequence/>
          <xs:attribute name="kind" type="xs:QName"/>
          <xs:attribute name="value" type="xs:string"/>
        </xs:complexType>
        <xs:complexType name="intMessageType">
          <xs:complexContent>
            <xs:restriction base="messageType">
              <xs:attribute name="value" type="xs:int"/>
            </xs:restriction>
          </xs:complexContent>
        </xs:complexType>
        <xs:element name="message" type="messageType">
          <xs:alternative test="resolve-QName(@kind,.)=xs:QName('xs:int')"
                          type="intMessageType"/>
          <xs:alternative type="xs:error"/>
        </xs:element>
      </xs:schema>
    XSD
  end

  it "selects alternatives by resolved QName comparison and rejects xs:error" do
    int_xml = '<message xmlns:xsd="http://www.w3.org/2001/XMLSchema" ' \
              'kind="xsd:int" value="42"/>'
    bad_int_xml = '<message xmlns:xsd="http://www.w3.org/2001/XMLSchema" ' \
                  'kind="xsd:int" value="abc"/>'
    error_xml = '<message xmlns:xsd="http://www.w3.org/2001/XMLSchema" ' \
                'kind="xsd:date" value="2020-01-01"/>'

    expect(validation_result(resolve_qname_schema, int_xml).valid?).to be(true)
    expect(validation_result(resolve_qname_schema, bad_int_xml).valid?)
      .to be(false)
    expect(validation_result(resolve_qname_schema, error_xml).valid?)
      .to be(false)
  end

  let(:base_uri_schema) do
    <<~XSD
      <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
        <xs:element name="when" type="unionType">
          <xs:alternative test="ends-with(base-uri(.), 'good.xml')"
                          type="xs:date"/>
          <xs:alternative type="xs:error"/>
        </xs:element>
        <xs:simpleType name="unionType">
          <xs:union memberTypes="xs:date xs:time"/>
        </xs:simpleType>
      </xs:schema>
    XSD
  end

  it "evaluates base-uri(.) against the document base URI" do
    xml = "<when>2020-01-01</when>"
    good = "file:///tmp/good.xml"
    bad = "file:///tmp/bad.xml"

    expect(validation_result(base_uri_schema, xml, base_uri: good).valid?)
      .to be(true)
    expect(validation_result(base_uri_schema, xml, base_uri: bad).valid?)
      .to be(false)
  end

  let(:cast_schema) do
    <<~XSD
      <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
        <xs:complexType name="base">
          <xs:simpleContent>
            <xs:extension base="xs:int">
              <xs:attribute name="flag" type="xs:boolean"/>
            </xs:extension>
          </xs:simpleContent>
        </xs:complexType>
        <xs:element name="n" type="base">
          <xs:alternative test="@flag cast as xs:boolean"
                          type="xs:error"/>
        </xs:element>
      </xs:schema>
    XSD
  end

  it "evaluates cast as xs:boolean in a CTA condition" do
    expect(validation_result(cast_schema, '<n flag="true">5</n>').valid?)
      .to be(false)
    expect(validation_result(cast_schema, '<n flag="false">5</n>').valid?)
      .to be(true)
  end
end
