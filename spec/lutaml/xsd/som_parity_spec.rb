# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require "lutaml/xsd"
require "lutaml/xsd/spa/schema_serializer"

RSpec.describe "SOM parity surfaces" do
  it "enumerates substitution group members and transitive closure" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "subs.xsd")
      File.write(path, <<~XSD)
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema"
                   targetNamespace="urn:som"
                   xmlns:tns="urn:som"
                   elementFormDefault="qualified">
          <xs:element name="item" type="xs:string"/>
          <xs:element name="special" type="xs:string" substitutionGroup="tns:item"/>
          <xs:element name="extra" type="xs:string" substitutionGroup="tns:special"/>
        </xs:schema>
      XSD
      repo = Lutaml::Xsd::SchemaRepository.new(files: [path])
      repo.parse.resolve

      members = repo.substitution_group_members("{urn:som}item")
      expect(members.map(&:name)).to eq(["special"])
      closure = repo.substitution_group_closure("{urn:som}item")
      expect(closure.map(&:name)).to eq(["item", "extra", "special"])
      expect(repo.substitution_group_members("{urn:som}special").map(&:name))
        .to eq(["extra"])
    end
  end

  it "resolves group and attributeGroup references including redefines" do
    Dir.mktmpdir do |dir|
      base = File.join(dir, "base.xsd")
      redefine = File.join(dir, "redef.xsd")
      File.write(base, <<~XSD)
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema"
                   targetNamespace="urn:lib" xmlns:tns="urn:lib">
          <xs:group name="G">
            <xs:sequence><xs:element name="orig" type="xs:string"/></xs:sequence>
          </xs:group>
          <xs:attributeGroup name="AG">
            <xs:attribute name="origAttr" type="xs:string"/>
          </xs:attributeGroup>
        </xs:schema>
      XSD
      File.write(redefine, <<~XSD)
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema"
                   targetNamespace="urn:lib" xmlns:tns="urn:lib">
          <xs:redefine schemaLocation="base.xsd">
            <xs:group name="G">
              <xs:sequence><xs:element name="redef" type="xs:string"/></xs:sequence>
            </xs:group>
            <xs:attributeGroup name="AG">
              <xs:attribute name="redefAttr" type="xs:string"/>
            </xs:attributeGroup>
          </xs:redefine>
        </xs:schema>
      XSD
      repo = Lutaml::Xsd::SchemaRepository.new(files: [base, redefine])
      repo.parse.resolve

      group = repo.find_group("{urn:lib}G")
      expect(group).not_to be_nil
      expect(repo.resolve_group_reference("{urn:lib}G")).to equal(group)
      expect(group.sequence.element.map(&:name)).to include("redef")

      ag = repo.find_attribute_group("{urn:lib}AG")
      expect(ag).not_to be_nil
      expect(repo.resolve_attribute_group_reference("{urn:lib}AG")).to equal(ag)
      expect(ag.attribute.map(&:name)).to include("redefAttr")

      ref = Lutaml::Xml::Schema::Xsd::Group.new(ref: "{urn:lib}G")
      expect(repo.resolve_group_reference(ref)).to equal(group)
    end
  end

  it "returns deterministic type ordering in a namespace" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "order.xsd")
      File.write(path, <<~XSD)
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema"
                   targetNamespace="urn:order">
          <xs:complexType name="ZType"/>
          <xs:simpleType name="MType"><xs:restriction base="xs:string"/></xs:simpleType>
          <xs:complexType name="AType"/>
        </xs:schema>
      XSD
      repo = Lutaml::Xsd::SchemaRepository.new(files: [path])
      repo.parse.resolve
      names = repo.types_in_namespace("urn:order").map { |t| t[:definition].name }
      expect(names).to eq(names.sort)
      expect(names).to contain_exactly("AType", "ZType", "MType")
    end
  end

  it "round-trips simple type facets losslessly" do
    xsd = <<~XSD
      <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
        <xs:simpleType name="StringFacets">
          <xs:restriction base="xs:string">
            <xs:pattern value="[A-Z]+"/>
            <xs:enumeration value="ALPHA"/>
            <xs:enumeration value="BETA"/>
            <xs:length value="5"/>
            <xs:minLength value="1"/>
            <xs:maxLength value="10"/>
            <xs:whiteSpace value="collapse"/>
          </xs:restriction>
        </xs:simpleType>
        <xs:simpleType name="DecimalFacets">
          <xs:restriction base="xs:decimal">
            <xs:totalDigits value="8"/>
            <xs:fractionDigits value="2"/>
            <xs:minInclusive value="0"/>
            <xs:maxInclusive value="100"/>
            <xs:minExclusive value="-1"/>
            <xs:maxExclusive value="101"/>
            <xs:minScale value="0"/>
            <xs:maxScale value="2"/>
          </xs:restriction>
        </xs:simpleType>
      </xs:schema>
    XSD
    schema = Lutaml::Xml::Schema::Xsd.parse(xsd)
    reparsed = Lutaml::Xml::Schema::Xsd.parse(schema.to_xml)

    original = schema.simple_type.find { |t| t.name == "StringFacets" }.restriction
    roundtrip = reparsed.simple_type.find { |t| t.name == "StringFacets" }.restriction
    {
      pattern: original.pattern.map(&:value),
      enumeration: original.enumeration.map(&:value),
      length: original.length.map(&:value),
      min_length: original.min_length.map(&:value),
      max_length: original.max_length.map(&:value),
      white_space: original.white_space.map(&:value),
    }.each do |facet, expected|
      expect(roundtrip.public_send(facet).map(&:value)).to eq(expected)
    end

    original_dec = schema.simple_type.find { |t| t.name == "DecimalFacets" }.restriction
    roundtrip_dec = reparsed.simple_type.find { |t| t.name == "DecimalFacets" }.restriction
    {
      total_digits: original_dec.total_digits.map(&:value),
      fraction_digits: original_dec.fraction_digits.map(&:value),
      min_inclusive: original_dec.min_inclusive.map(&:value),
      max_inclusive: original_dec.max_inclusive.map(&:value),
      min_exclusive: original_dec.min_exclusive.map(&:value),
      max_exclusive: original_dec.max_exclusive.map(&:value),
      min_scale: original_dec.min_scale.map(&:value),
      max_scale: original_dec.max_scale.map(&:value),
    }.each do |facet, expected|
      expect(roundtrip_dec.public_send(facet).map(&:value)).to eq(expected)
    end
  end

  it "exports mermaid and DOT derivation diagrams in the SPA payload" do
    Dir.mktmpdir do |dir|
      path = File.join(dir, "hier.xsd")
      File.write(path, <<~XSD)
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema"
                   targetNamespace="urn:hier" xmlns:tns="urn:hier">
          <xs:complexType name="BaseType"/>
          <xs:complexType name="DerivedType">
            <xs:complexContent>
              <xs:extension base="tns:BaseType">
                <xs:sequence><xs:element name="x" type="xs:string"/></xs:sequence>
              </xs:extension>
            </xs:complexContent>
          </xs:complexType>
        </xs:schema>
      XSD
      repo = Lutaml::Xsd::SchemaRepository.new(files: [path])
      repo.parse.resolve
      payload = Lutaml::Xsd::Spa::SchemaSerializer.new(repo).serialize
      graph = payload[:hierarchy]["DerivedType"]
      expect(graph[:chain]).to include("DerivedType --> BaseType")
      expect(graph[:mermaid].join("\n")).to include("DerivedType")
      expect(graph[:dot]).to include("digraph derivation")
      expect(graph[:dot]).to include('"DerivedType" -> "BaseType"')
    end
  end
end
