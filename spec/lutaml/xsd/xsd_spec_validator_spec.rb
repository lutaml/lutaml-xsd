# frozen_string_literal: true

require "spec_helper"
require "lutaml/xsd/xsd_spec_validator"

RSpec.describe Lutaml::Xsd::XsdSpecValidator do
  def parse_schema(xml)
    Lutaml::Xml::Schema::Xsd.parse(xml)
  end

  def repository_with(schemas)
    Struct.new(:all_schemas).new(schemas)
  end

  let(:repository) { repository_with({}) }

  describe "#initialize" do
    it "creates validator with default version 1.0" do
      validator = described_class.new(repository)
      expect(validator.version).to eq("1.0")
    end

    it "creates validator with specified version" do
      validator = described_class.new(repository, version: "1.1")
      expect(validator.version).to eq("1.1")
    end
  end

  describe "#validate" do
    let(:schema) do
      parse_schema(<<~XSD)
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema"
                   targetNamespace="http://example.com/ns1"
                   elementFormDefault="qualified"
                   attributeFormDefault="unqualified"/>
      XSD
    end

    let(:repository) { repository_with({ "schema1.xsd" => schema }) }

    it "returns SpecComplianceReport" do
      validator = described_class.new(repository)
      report = validator.validate

      expect(report).to be_a(Lutaml::Xsd::SpecComplianceReport)
      expect(report.version).to eq("1.0")
      expect(report.schemas_checked).to eq(1)
    end

    it "validates without errors for compliant schemas" do
      validator = described_class.new(repository)
      report = validator.validate

      expect(report.valid).to be true
      expect(report.errors).to be_empty
    end

    context "with missing target namespace" do
      let(:schema) do
        parse_schema(<<~XSD)
          <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema"
                     elementFormDefault="qualified"
                     attributeFormDefault="unqualified"/>
        XSD
      end

      it "reports warning for missing target namespace" do
        validator = described_class.new(repository)
        report = validator.validate

        expect(report.warnings).to include(
          match(/schema1\.xsd has no target namespace/),
        )
      end
    end

    context "with duplicate definitions" do
      let(:repository) do
        schema_xml = <<~XSD
          <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema"
                     targetNamespace="http://example.com/ns"
                     elementFormDefault="qualified"
                     attributeFormDefault="unqualified">
            <xs:complexType name="MyType"/>
          </xs:schema>
        XSD

        schemas = {
          "schema1.xsd" => parse_schema(schema_xml),
          "schema2.xsd" => parse_schema(schema_xml),
        }
        repository_with(schemas)
      end

      it "reports error for duplicate type definitions" do
        validator = described_class.new(repository)
        report = validator.validate

        expect(report.valid).to be false
        expect(report.errors).to include(
          match(/Duplicate complexType 'MyType'/),
        )
      end
    end
  end
end

RSpec.describe Lutaml::Xsd::SpecComplianceReport do
  describe "#initialize" do
    it "creates report with all attributes" do
      report = described_class.new(
        version: "1.0",
        valid: true,
        errors: [],
        warnings: ["warning1"],
        schemas_checked: 5,
      )

      expect(report.version).to eq("1.0")
      expect(report.valid).to be true
      expect(report.errors).to eq([])
      expect(report.warnings).to eq(["warning1"])
      expect(report.schemas_checked).to eq(5)
    end
  end

  describe "#to_h" do
    it "converts to hash with all fields" do
      report = described_class.new(
        version: "1.0",
        valid: true,
        errors: ["error1"],
        warnings: ["warning1"],
        schemas_checked: 3,
      )

      hash = report.to_h

      expect(hash).to include(
        xsd_version: "1.0",
        valid: true,
        schemas_checked: 3,
        errors: ["error1"],
        warnings: ["warning1"],
        error_count: 1,
        warning_count: 1,
      )
    end
  end
end

RSpec.describe Lutaml::Xsd::TargetNamespaceRule do
  let(:rule) { described_class.new("1.0") }

  def repository_with_schema(schema)
    Struct.new(:all_schemas).new({ "test.xsd" => schema })
  end

  describe "#validate" do
    it "reports warning for schema without target namespace" do
      schema = Lutaml::Xml::Schema::Xsd.parse(<<~XSD)
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema"/>
      XSD
      repository = repository_with_schema(schema)

      result = rule.validate(repository)

      expect(result[:warnings]).to include(
        match(/test\.xsd has no target namespace/),
      )
    end

    it "reports warning for non-URI target namespace" do
      schema = Lutaml::Xml::Schema::Xsd.parse(<<~XSD)
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema"
                   targetNamespace="just-a-string"/>
      XSD
      repository = repository_with_schema(schema)

      result = rule.validate(repository)

      expect(result[:warnings]).to include(
        match(/is not a URI/),
      )
    end

    it "passes for valid HTTP URI namespace" do
      schema = Lutaml::Xml::Schema::Xsd.parse(<<~XSD)
        <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema"
                   targetNamespace="http://example.com/ns"/>
      XSD
      repository = repository_with_schema(schema)

      result = rule.validate(repository)

      expect(result[:warnings]).to be_empty
    end
  end
end

RSpec.describe Lutaml::Xsd::DuplicateDefinitionRule do
  let(:rule) { described_class.new("1.0") }

  def schema_with_complex_type(namespace, type_name = "MyType")
    Lutaml::Xml::Schema::Xsd.parse(<<~XSD)
      <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema"
                 targetNamespace="#{namespace}">
        <xs:complexType name="#{type_name}"/>
      </xs:schema>
    XSD
  end

  def repository_with(schemas)
    Struct.new(:all_schemas).new(schemas)
  end

  describe "#validate" do
    it "detects duplicate complex types in same namespace" do
      schemas = {
        "schema1.xsd" => schema_with_complex_type("http://example.com/ns"),
        "schema2.xsd" => schema_with_complex_type("http://example.com/ns"),
      }
      repository = repository_with(schemas)

      result = rule.validate(repository)

      expect(result[:errors]).to include(
        match(/Duplicate complexType 'MyType'/),
      )
    end

    it "allows same name in different namespaces" do
      schemas = {
        "schema1.xsd" => schema_with_complex_type("http://example.com/ns1"),
        "schema2.xsd" => schema_with_complex_type("http://example.com/ns2"),
      }
      repository = repository_with(schemas)

      result = rule.validate(repository)

      expect(result[:errors]).to be_empty
    end
  end
end
