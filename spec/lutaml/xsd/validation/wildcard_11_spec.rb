# frozen_string_literal: true

require "spec_helper"
require "lutaml/xsd"
require "lutaml/xsd/validation/validator"

# The XSD 1.1 wildcard semantics: notNamespace complements the
# namespace set; notQName excludes exact names, globally declared ones
# (##defined) and sibling declarations with their substitution members
# (##definedSibling); an extension merges its attribute wildcards by
# the spec union. Each spec mirrors a W3C suite verdict (wild011,
# wild012, wild030, wild052, wild053, wild072, wild083).
RSpec.describe "XSD 1.1 wildcard semantics" do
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

  describe "notNamespace element wildcards" do
    let(:xsd_source) do
      <<~XSD
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema"
                   targetNamespace="http://eden.com/"
                   xmlns:e="http://eden.com/">
          <xs:element name="eden">
            <xs:complexType>
              <xs:sequence>
                <xs:any notNamespace="##targetNamespace ##local"
                        processContents="lax" minOccurs="0"
                        maxOccurs="unbounded"/>
              </xs:sequence>
            </xs:complexType>
          </xs:element>
          <xs:element name="global"/>
        </xs:schema>
      XSD
    end

    it "rejects a child in the target namespace" do
      result = validator_for(xsd_source).validate(
        '<eden xmlns="http://eden.com/"><eve/></eden>',
      )

      expect(result.valid?).to be(false)
    end

    it "admits a child in a foreign namespace" do
      result = validator_for(xsd_source).validate(
        '<eden xmlns="http://eden.com/" ' \
        'xmlns:f="http://foreign.example/"><f:eve/></eden>',
      )

      expect(result.valid?).to be(true)
    end

    it "admits a child in no namespace when ##local is absent from the list" do
      source = xsd_source.sub('notNamespace="##targetNamespace ##local"',
                              'notNamespace="##targetNamespace"')
      result = validator_for(source).validate(
        '<eden xmlns="http://eden.com/"><eve xmlns=""/></eden>',
      )

      expect(result.valid?).to be(true)
    end
  end

  describe "notQName ##defined element wildcards" do
    let(:xsd_source) do
      <<~XSD
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
          <xs:element name="zing">
            <xs:complexType>
              <xs:all>
                <xs:element name="name" type="xs:string"/>
                <xs:any namespace="##any" notQName="##defined"
                        processContents="skip"/>
              </xs:all>
            </xs:complexType>
          </xs:element>
          <xs:element name="zang"/>
        </xs:schema>
      XSD
    end

    it "admits an undeclared element beside the wildcard" do
      result = validator_for(xsd_source).validate(
        "<zing><name/><nome/></zing>",
      )

      expect(result.valid?).to be(true)
    end

    it "admits a repeated sibling-declared name — the exclusion is globals only" do
      result = validator_for(xsd_source).validate(
        "<zing><name/><name/></zing>",
      )

      expect(result.valid?).to be(true)
    end

    it "rejects a globally declared element beside the wildcard" do
      result = validator_for(xsd_source).validate(
        "<zing><name/><zang/></zing>",
      )

      expect(result.valid?).to be(false)
    end
  end

  describe "notQName QName items" do
    let(:xsd_source) do
      <<~XSD
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema"
                   xmlns:x="http://extra.com/">
          <xs:element name="computer">
            <xs:complexType>
              <xs:all>
                <xs:element name="CPU" type="xs:string"/>
                <xs:any processContents="lax" notQName="speaker x:monitor"
                        minOccurs="0" maxOccurs="unbounded"/>
              </xs:all>
            </xs:complexType>
          </xs:element>
        </xs:schema>
      XSD
    end

    it "excludes the unprefixed item's no-namespace name" do
      result = validator_for(xsd_source).validate(
        "<computer><CPU/><speaker/></computer>",
      )

      expect(result.valid?).to be(false)
    end

    it "excludes the prefixed item's bound namespace name" do
      result = validator_for(xsd_source).validate(
        '<computer xmlns:x="http://extra.com/"><CPU/><x:monitor/></computer>',
      )

      expect(result.valid?).to be(false)
    end

    it "admits other names" do
      result = validator_for(xsd_source).validate(
        "<computer><CPU/><memory/></computer>",
      )

      expect(result.valid?).to be(true)
    end
  end

  describe "notQName ##definedSibling element wildcards" do
    let(:xsd_source) do
      <<~XSD
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
          <xs:element name="root">
            <xs:complexType>
              <xs:all>
                <xs:element ref="a" minOccurs="0"/>
                <xs:element name="b" type="xs:string" minOccurs="0"/>
                <xs:any notQName="##definedSibling" processContents="skip"
                        minOccurs="0" maxOccurs="unbounded"/>
              </xs:all>
            </xs:complexType>
          </xs:element>
          <xs:element name="a" type="xs:string"/>
          <xs:element name="A" substitutionGroup="a"/>
        </xs:schema>
      XSD
    end

    it "excludes a sibling-declared name from the wildcard" do
      result = validator_for(xsd_source).validate(
        "<root><a/><a/></root>",
      )

      expect(result.valid?).to be(false)
    end

    it "excludes a sibling head's substitution member" do
      result = validator_for(xsd_source).validate(
        "<root><a/><A/></root>",
      )

      expect(result.valid?).to be(false)
    end

    it "admits a name no sibling declares" do
      result = validator_for(xsd_source).validate(
        "<root><a/><zizz/></root>",
      )

      expect(result.valid?).to be(true)
    end
  end

  describe "attribute wildcard notNamespace and ##defined" do
    let(:xsd_source) do
      <<~XSD
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema"
                   targetNamespace="http://eden.com/">
          <xs:element name="eden">
            <xs:complexType>
              <xs:sequence/>
              <xs:anyAttribute notNamespace="##targetNamespace ##local"
                               processContents="lax"/>
            </xs:complexType>
          </xs:element>
          <xs:attribute name="surprise" type="xs:boolean"/>
        </xs:schema>
      XSD
    end

    it "rejects an attribute in the target namespace" do
      result = validator_for(xsd_source).validate(
        '<eden xmlns="http://eden.com/" z:cain="abel" ' \
        'xmlns:z="http://eden.com/"/>',
      )

      expect(result.valid?).to be(false)
    end

    it "rejects an unqualified attribute when ##local is excluded" do
      result = validator_for(xsd_source).validate(
        '<eden xmlns="http://eden.com/" cain="abel"/>',
      )

      expect(result.valid?).to be(false)
    end

    it "admits an attribute in a foreign namespace" do
      result = validator_for(xsd_source).validate(
        '<eden xmlns="http://eden.com/" z:cain="abel" ' \
        'xmlns:z="http://cain.com/"/>',
      )
      expect(result.valid?).to be(true)
    end
  end

  describe "the extension attribute-wildcard union" do
    let(:xsd_source) do
      <<~XSD
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
          <xs:complexType name="B">
            <xs:sequence/>
            <xs:anyAttribute notQName="##defined no-surprise"
                             processContents="skip"/>
          </xs:complexType>
          <xs:complexType name="E">
            <xs:complexContent>
              <xs:extension base="B">
                <xs:sequence/>
                <xs:anyAttribute
                    notNamespace="http://www.w3.org/XML/1998/namespace"
                    notQName="surprise no-surprise"
                    processContents="skip"/>
              </xs:extension>
            </xs:complexContent>
          </xs:complexType>
          <xs:element name="e" type="E"/>
          <xs:attribute name="surprise" type="xs:boolean"/>
        </xs:schema>
      XSD
    end

    it "admits a name one layer excludes but the other admits" do
      result = validator_for(xsd_source).validate(
        '<e surprise="true" xml:space="preserve"/>',
      )

      expect(result.valid?).to be(true)
    end

    it "rejects a name every layer excludes" do
      result = validator_for(xsd_source).validate(
        '<e no-surprise="x"/>',
      )

      expect(result.valid?).to be(false)
    end
  end
end
