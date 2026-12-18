# frozen_string_literal: true

require "spec_helper"
require "lutaml/xsd"
require "lutaml/xsd/validation/validator"
require "lutaml/xsd/validation/schematron_ruleset"
require "lutaml/xsd/validation/schematron_evaluator"
require "lutaml/xsd/validation/rules/schematron_rule"

RSpec.describe "ISO Schematron rule-engine plugin" do
  let(:ruleset_path) do
    File.join(__dir__, "..", "..", "..", "fixtures", "schematron", "sample.sch")
  end

  let(:schema) do
    Lutaml::Xml::Schema::Xsd.parse(<<~XSD)
      <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
        <xs:element name="standard">
          <xs:complexType>
            <xs:sequence>
              <xs:any processContents="lax" minOccurs="0" maxOccurs="unbounded"/>
            </xs:sequence>
            <xs:anyAttribute processContents="lax"/>
          </xs:complexType>
        </xs:element>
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
    end.new({ schema.target_namespace.to_s => schema })
  end

  let(:config) do
    Lutaml::Xsd::Validation::ValidationConfiguration.new(
      "validation" => {
        "features" => { "engine_validation" => false },
        "schematron" => { "rulesets" => [ruleset_path] },
      },
    )
  end

  def validate(xml)
    Lutaml::Xsd::Validation::ValidationJob.new(
      xml_content: xml,
      repository: repository,
      rule_registry: Lutaml::Xsd::Validation::RuleRegistry.default(config),
      config: config,
    ).execute
  end

  it "parses the ruleset patterns, assertions and namespace bindings" do
    ruleset = Lutaml::Xsd::Validation::SchematronRuleset.load(ruleset_path)

    expect(ruleset.title).to eq("Sample STS conformance rules")
    expect(ruleset.namespaces["xlink"]).to eq("http://www.w3.org/1999/xlink")
    expect(ruleset.patterns.map(&:id)).to eq(%w[structural standard-rules identifier-rules advisory])
    ids = ruleset.patterns.flat_map do |pattern|
      pattern.rules.flat_map { |rule| rule.assertions.map(&:id) }
    end
    expect(ids).to include("root-element", "dtd-version", "unique-id",
                           "national-foreword")
  end

  it "passes a conforming document" do
    xml = <<~XML
      <standard dtd-version="1.2">
        <processing-meta tagset-family="sts"/>
        <front id="f1"><sec/></front>
      </standard>
    XML

    result = validate(xml)

    expect(result.valid?).to be(true)
    expect(result.errors).to be_empty
    expect(result.warnings).to be_empty
  end

  it "reports assert failures as errors with location and id context" do
    result = validate('<standard dtd-version="1.0"/>')

    expect(result.valid?).to be(false)
    codes = result.errors.map(&:code)
    expect(codes).to include("schematron_assert")
    ids = result.errors.map { |e| e.context[:schematron_id] }
    expect(ids).to include("dtd-version", "processing-meta")
    finding = result.errors.find { |e| e.context[:schematron_id] == "dtd-version" }
    expect(finding.location).to eq("/standard[1]")
    expect(finding.message).to include("NISO STS 1.2")
  end

  it "fires report findings as warnings" do
    xml = <<~XML
      <standard dtd-version="1.2">
        <processing-meta tagset-family="sts"/>
        <front id="f1"/>
      </standard>
    XML

    result = validate(xml)

    expect(result.errors).to be_empty
    expect(result.warnings.map { |w| w.context[:schematron_id] })
      .to eq(["national-foreword"])
  end

  it "evaluates matches() and current() on attribute contexts" do
    xml = <<~XML
      <standard dtd-version="1.2">
        <processing-meta tagset-family="sts"/>
        <front id="f1"><sec/></front>
        <body id="f1"/>
      </standard>
    XML

    result = validate(xml)

    unique = result.errors.select { |e| e.context[:schematron_id] == "unique-id" }
    expect(unique.length).to eq(2)
    expect(unique.map(&:location)).to eq(["/standard[1]/front[1]/@id",
                                          "/standard[1]/body[1]/@id"])
  end

  it "lowers XPath 2.0 conditionals, quantifiers, matches and ||" do
    ruleset_xml = <<~SCH
      <schema xmlns="http://purl.oclc.org/dsdl/schematron" queryBinding="xslt2">
        <pattern id="xpath2">
          <rule context="doc">
            <assert id="all-positive"
                    test="every $i in item satisfies number($i) gt 0">
              Items must be positive.
            </assert>
            <assert id="title-match"
                    test="if (exists(title)) then matches(normalize-space(title), '^Hello', 'i') else true()">
              Title must start with Hello.
            </assert>
          </rule>
          <rule context="doc/item">
            <assert id="concat-label" test="starts-with(@label, 'A' || '.')">
              Label must start with A.
            </assert>
          </rule>
        </pattern>
      </schema>
    SCH
    ruleset_path = File.join(Dir.mktmpdir, "xpath2.sch")
    File.write(ruleset_path, ruleset_xml)

    validator_config = Lutaml::Xsd::Validation::ValidationConfiguration.new(
      "validation" => {
        "features" => { "engine_validation" => false },
        "schematron" => { "rulesets" => [ruleset_path] },
      },
    )
    result = Lutaml::Xsd::Validation::ValidationJob.new(
      xml_content: "<doc><title>  hello world</title>" \
                   '<item label="A.1">2</item><item label="B.2">0</item></doc>',
      repository: repository,
      rule_registry: Lutaml::Xsd::Validation::RuleRegistry.default(
        validator_config,
      ),
      config: validator_config,
    ).execute

    ids = result.errors.map { |e| e.context[:schematron_id] }
    expect(ids).to include("all-positive", "concat-label")
    expect(ids).not_to include("title-match")
  end
end
