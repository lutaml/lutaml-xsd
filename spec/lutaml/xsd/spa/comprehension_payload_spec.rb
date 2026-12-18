# frozen_string_literal: true

require "spec_helper"
require "lutaml/xsd"
require "lutaml/xsd/spa/schema_serializer"

RSpec.describe "SPA comprehension payload (dependencies + coverage)" do
  let(:main_schema) do
    Lutaml::Xml::Schema::Xsd.parse(<<~XSD)
      <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema"
                 xmlns:tns="http://example.com/main"
                 targetNamespace="http://example.com/main"
                 elementFormDefault="qualified">
        <xs:import namespace="http://example.com/common"
                   schemaLocation="common.xsd"/>
        <xs:element name="root" type="tns:RootType"/>
        <xs:complexType name="RootType">
          <xs:sequence>
            <xs:element name="item" type="tns:UsedType"/>
          </xs:sequence>
        </xs:complexType>
        <xs:simpleType name="UsedType">
          <xs:restriction base="xs:string"/>
        </xs:simpleType>
        <xs:simpleType name="UnusedType">
          <xs:restriction base="xs:string"/>
        </xs:simpleType>
      </xs:schema>
    XSD
  end

  let(:common_schema) do
    Lutaml::Xml::Schema::Xsd.parse(<<~XSD)
      <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema"
                 targetNamespace="http://example.com/common"
                 elementFormDefault="qualified">
        <xs:complexType name="CommonType">
          <xs:sequence>
            <xs:element name="v" type="xs:string"/>
          </xs:sequence>
        </xs:complexType>
      </xs:schema>
    XSD
  end

  let(:repository) do
    Class.new(Lutaml::Xsd::SchemaRepository) do
      def initialize(schemas)
        super()
        @fixture_schemas = schemas
      end

      def all_schemas
        @fixture_schemas
      end
    end.new({
              "main.xsd" => main_schema,
              "common.xsd" => common_schema,
            })
  end

  let(:payload) do
    Lutaml::Xsd::Spa::SchemaSerializer.new(repository).serialize
  end

  it "emits the schema import/include dependency graph" do
    edges = payload[:dependencies][:edges]

    expect(edges.size).to eq(1)
    edge = edges.first
    expect(edge[:from_name]).to eq("main")
    expect(edge[:kind]).to eq("import")
    expect(edge[:to_name]).to eq("common")
    expect(edge[:schema_location]).to eq("common.xsd")
  end

  it "emits coverage from entrypoint element types" do
    coverage = payload[:coverage]
    summary = coverage[:summary]

    expect(summary[:total_types]).to eq(4)
    expect(summary[:used_types]).to eq(2)
    expect(summary[:unused_types]).to eq(2)
    expect(summary[:coverage_percentage]).to eq(50.0)
    expect(summary[:entry_types])
      .to include("{http://example.com/main}RootType")

    expect(coverage[:unused_type_details].map { |t| t[:name] })
      .to contain_exactly("UnusedType", "CommonType")
    expect(coverage[:by_namespace].keys)
      .to contain_exactly("http://example.com/main",
                          "http://example.com/common")
  end
end
