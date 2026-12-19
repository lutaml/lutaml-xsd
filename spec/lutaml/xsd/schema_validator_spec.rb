# frozen_string_literal: true

require "spec_helper"

RSpec.describe Lutaml::Xsd::SchemaValidator do
  let(:valid_schema) do
    <<~XSD
      <?xml version="1.0" encoding="UTF-8"?>
      <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema"
                 targetNamespace="http://example.com/test"
                 elementFormDefault="qualified">
        <xs:element name="person" type="xs:string"/>
      </xs:schema>
    XSD
  end

  let(:xsd_1_1_schema) do
    <<~XSD
      <?xml version="1.0" encoding="UTF-8"?>
      <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
        <xs:element name="value">
          <xs:complexType>
            <xs:assert test="true()"/>
          </xs:complexType>
        </xs:element>
      </xs:schema>
    XSD
  end

  describe "#initialize" do
    it "defaults to XSD 1.0" do
      expect(described_class.new.version).to eq("1.0")
    end

    it "accepts XSD 1.1" do
      expect(described_class.new(version: "1.1").version).to eq("1.1")
    end

    it "raises ArgumentError for unsupported versions" do
      expect { described_class.new(version: "2.0") }
        .to raise_error(ArgumentError, /Invalid XSD version: 2.0/)
    end
  end

  describe "#validate" do
    it "returns true for a valid XSD 1.0 schema" do
      expect(described_class.new.validate(valid_schema)).to be true
    end

    it "raises SchemaValidationError for a non-schema root" do
      validator = described_class.new
      expect { validator.validate("<root><child>x</child></root>") }
        .to raise_error(Lutaml::Xsd::SchemaValidationError,
                        /root element must be 'schema', found 'root'/)
    end

    it "raises SchemaValidationError for the wrong namespace" do
      validator = described_class.new
      schema = '<xs:schema xmlns:xs="http://example.com/wrong"/>'
      expect { validator.validate(schema) }
        .to raise_error(Lutaml::Xsd::SchemaValidationError,
                        /invalid namespace/)
    end

    it "raises SchemaValidationError for malformed XML" do
      validator = described_class.new
      expect { validator.validate("<xs:schema") }
        .to raise_error(Lutaml::Xsd::SchemaValidationError,
                        /Invalid XML syntax/)
    end

    it "rejects XSD 1.1 features under a 1.0 validator" do
      validator = described_class.new(version: "1.0")
      expect { validator.validate(xsd_1_1_schema) }
        .to raise_error(Lutaml::Xsd::SchemaValidationError,
                        /XSD 1\.1 features.*xs:assert/)
    end

    it "accepts XSD 1.1 features under a 1.1 validator" do
      validator = described_class.new(version: "1.1")
      expect(validator.validate(xsd_1_1_schema)).to be true
    end
  end

  describe ".detect_version" do
    it "returns 1.0 for a plain XSD 1.0 schema" do
      expect(described_class.detect_version(valid_schema)).to eq("1.0")
    end

    it "returns 1.1 when XSD 1.1 features are present" do
      expect(described_class.detect_version(xsd_1_1_schema)).to eq("1.1")
    end

    it "defaults to 1.0 for unparseable content" do
      expect(described_class.detect_version("<not-xml")).to eq("1.0")
    end
  end

  describe "integration with Lutaml::Xsd.parse" do
    it "parses a valid schema" do
      schema = Lutaml::Xsd.parse(valid_schema)
      expect(schema.target_namespace).to eq("http://example.com/test")
    end

    it "raises Lutaml::Xsd::SchemaValidationError for an invalid schema" do
      expect { Lutaml::Xsd.parse("<root/>") }
        .to raise_error(Lutaml::Xsd::SchemaValidationError,
                        /root element must be 'schema'/)
    end

    it "allows skipping validation" do
      expect(Lutaml::Xsd.parse("<root/>", validate_schema: false))
        .to be_a(Lutaml::Xml::Schema::Xsd::Schema)
    end
  end
end
