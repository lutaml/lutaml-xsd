# frozen_string_literal: true

require "spec_helper"
require "lutaml/xsd"
require "lutaml/xsd/validation/validator"

# The type-level openContent wildcard (XSD 1.1 §3.9.3): mode `suffix`
# admits wildcard-matching elements after the declared content, mode
# `interleave` (the default) anywhere, `none` closes it, and an
# extension keeps the base's open content. Mirrors the Open-family
# suite verdicts (open001, open003, open004, open012).
RSpec.describe "type-level openContent" do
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

  let(:suffix_schema) do
    <<~XSD
      <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema"
                 xmlns:o="http://open.com/">
        <xs:element name="doc">
          <xs:complexType>
            <xs:openContent mode="suffix">
              <xs:any namespace="http://open.com/" processContents="lax"/>
            </xs:openContent>
            <xs:sequence>
              <xs:element name="a"/>
              <xs:element name="b" minOccurs="0"/>
            </xs:sequence>
          </xs:complexType>
        </xs:element>
      </xs:schema>
    XSD
  end

  it "admits wildcard elements after the declared content" do
    result = validator_for(suffix_schema).validate(
      '<doc xmlns:o="http://open.com/"><a/><b/><o:extra/></doc>',
    )

    expect(result.valid?).to be(true)
  end

  it "rejects a wildcard element before the declared content in suffix mode" do
    result = validator_for(suffix_schema).validate(
      '<doc xmlns:o="http://open.com/"><o:extra/><a/></doc>',
    )

    expect(result.valid?).to be(false)
  end

  it "accepts an instance with no wildcard element at all" do
    result = validator_for(suffix_schema).validate("<doc><a/></doc>")

    expect(result.valid?).to be(true)
  end

  it "admits wildcard elements anywhere in interleave mode" do
    xsd = <<~XSD
      <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema"
                 xmlns:o="http://open.com/">
        <xs:element name="doc">
          <xs:complexType>
            <xs:openContent>
              <xs:any namespace="http://open.com/" processContents="lax"/>
            </xs:openContent>
            <xs:sequence>
              <xs:element name="a"/>
              <xs:element name="b"/>
            </xs:sequence>
          </xs:complexType>
        </xs:element>
      </xs:schema>
    XSD

    result = validator_for(xsd).validate(
      '<doc xmlns:o="http://open.com/"><o:extra/><a/><o:extra/><b/></doc>',
    )

    expect(result.valid?).to be(true)
  end

  it "rejects elements outside the wildcard's namespace" do
    xsd = <<~XSD
      <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema"
                 xmlns:o="http://open.com/">
        <xs:element name="doc">
          <xs:complexType>
            <xs:openContent>
              <xs:any namespace="http://open.com/" processContents="lax"/>
            </xs:openContent>
            <xs:sequence>
              <xs:element name="a"/>
            </xs:sequence>
          </xs:complexType>
        </xs:element>
      </xs:schema>
    XSD

    result = validator_for(xsd).validate(
      '<doc xmlns:f="http://foreign.example/"><a/><f:extra/></doc>',
    )

    expect(result.valid?).to be(false)
  end

  it "keeps the base's open content through an extension" do
    xsd = <<~XSD
      <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema"
                 xmlns:o="http://open.com/">
        <xs:complexType name="B">
          <xs:openContent mode="suffix">
            <xs:any namespace="http://open.com/" processContents="lax"/>
          </xs:openContent>
          <xs:sequence>
            <xs:element name="a"/>
          </xs:sequence>
        </xs:complexType>
        <xs:element name="doc">
          <xs:complexType>
            <xs:complexContent>
              <xs:extension base="B">
                <xs:sequence>
                  <xs:element name="d" minOccurs="0"/>
                </xs:sequence>
              </xs:extension>
            </xs:complexContent>
          </xs:complexType>
        </xs:element>
      </xs:schema>
    XSD

    result = validator_for(xsd).validate(
      '<doc xmlns:o="http://open.com/"><a/><d/><o:extra/></doc>',
    )

    expect(result.valid?).to be(true)
  end

  it "suppresses defaultOpenContent with mode none" do
    xsd = <<~XSD
      <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema"
                 xmlns:o="http://open.com/">
        <xs:defaultOpenContent mode="suffix">
          <xs:any namespace="http://open.com/" processContents="lax"/>
        </xs:defaultOpenContent>
        <xs:element name="doc">
          <xs:complexType>
            <xs:openContent mode="none"/>
            <xs:sequence>
              <xs:element name="a"/>
            </xs:sequence>
          </xs:complexType>
        </xs:element>
      </xs:schema>
    XSD

    result = validator_for(xsd).validate(
      '<doc xmlns:o="http://open.com/"><a/><o:extra/></doc>',
    )

    expect(result.valid?).to be(false)
  end

  it "keeps base open content when an extension declares mode none" do
    xsd = <<~XSD
      <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema"
                 xmlns:o="http://open.com/">
        <xs:complexType name="B">
          <xs:openContent mode="suffix">
            <xs:any namespace="http://open.com/" processContents="lax"/>
          </xs:openContent>
          <xs:sequence>
            <xs:element name="a"/>
          </xs:sequence>
        </xs:complexType>
        <xs:element name="doc">
          <xs:complexType>
            <xs:complexContent>
              <xs:extension base="B">
                <xs:openContent mode="none"/>
                <xs:sequence>
                  <xs:element name="d" minOccurs="0"/>
                </xs:sequence>
              </xs:extension>
            </xs:complexContent>
          </xs:complexType>
        </xs:element>
      </xs:schema>
    XSD

    result = validator_for(xsd).validate(
      '<doc xmlns:o="http://open.com/"><a/><d/><o:extra/></doc>',
    )

    expect(result.valid?).to be(true)
  end
end
