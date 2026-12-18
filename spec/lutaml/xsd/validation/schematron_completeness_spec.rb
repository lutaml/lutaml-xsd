# frozen_string_literal: true

require "spec_helper"
require "tmpdir"
require "lutaml/xsd"
require "lutaml/xsd/validation/validator"
require "lutaml/xsd/validation/schematron_ruleset"
require "lutaml/xsd/validation/schematron_evaluator"
require "lutaml/xsd/validation/rules/schematron_rule"

RSpec.describe "ISO Schematron completeness" do
  let(:schema) do
    Lutaml::Xml::Schema::Xsd.parse(<<~XSD)
      <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
        <xs:element name="doc">
          <xs:complexType>
            <xs:sequence>
              <xs:any processContents="lax" minOccurs="0" maxOccurs="unbounded"/>
            </xs:sequence>
            <xs:anyAttribute processContents="lax"/>
          </xs:complexType>
        </xs:element>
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

  def validate_ruleset(content, xml, phase: nil)
    Dir.mktmpdir do |dir|
      file = File.join(dir, "rules.sch")
      File.write(file, content)
      config = Lutaml::Xsd::Validation::ValidationConfiguration.new(
        "validation" => {
          "features" => { "engine_validation" => false },
          "schematron" => {
            "rulesets" => [file],
            "phase" => phase,
          }.compact,
        },
      )
      Lutaml::Xsd::Validation::ValidationJob.new(
        xml_content: xml,
        repository: repository,
        rule_registry: Lutaml::Xsd::Validation::RuleRegistry.default(config),
        config: config,
      ).execute
    end
  end

  it "supports phases, abstract patterns, abstract rules and extends" do
    ruleset_xml = <<~SCH
      <schema xmlns="http://purl.oclc.org/dsdl/schematron" defaultPhase="p1">
        <pattern id="pat-lib" abstract="true">
          <rule context="doc">
            <assert id="lib-ok" test="@ok = 'yes'">base pattern failed</assert>
          </rule>
        </pattern>
        <pattern abstract="true" id="rule-lib">
          <rule abstract="true" id="check-ok" context="item">
            <assert id="abstract-rule" test="@ok = 'yes'">abstract rule failed</assert>
          </rule>
        </pattern>
        <pattern id="p1">
          <extends pattern="pat-lib"/>
        </pattern>
        <pattern id="p1b">
          <rule context="item">
            <extends rule="check-ok"/>
            <assert id="p1-count" test="@ok = 'yes'">item rule failed</assert>
          </rule>
        </pattern>
        <pattern id="p2">
          <rule context="doc">
            <assert id="p2-only" test="@ok = 'no'">p2 failed</assert>
          </rule>
        </pattern>
        <phase id="p1"><active pattern="p1"/><active pattern="p1b"/></phase>
        <phase id="p2"><active pattern="p2"/></phase>
      </schema>
    SCH

    default_phase = validate_ruleset(ruleset_xml, "<doc><item/></doc>")
    ids = default_phase.errors.map { |e| e.context[:schematron_id] }
    expect(ids).to include("lib-ok", "p1-count", "abstract-rule")
    expect(ids).not_to include("p2-only")

    p2 = validate_ruleset(ruleset_xml, "<doc><item/></doc>", phase: "p2")
    p2_ids = p2.errors.map { |e| e.context[:schematron_id] }
    expect(p2_ids).to include("p2-only")
    expect(p2_ids).not_to include("p1-count")
  end

  it "loads included rulesets relative to the ruleset file" do
    Dir.mktmpdir do |dir|
      File.write(File.join(dir, "common.sch"), <<~SCH)
        <schema xmlns="http://purl.oclc.org/dsdl/schematron">
          <pattern id="included">
            <rule context="doc">
              <assert id="inc-req" test="@present = '1'">included rule failed</assert>
            </rule>
          </pattern>
        </schema>
      SCH
      main = File.join(dir, "main.sch")
      File.write(main, <<~SCH)
        <schema xmlns="http://purl.oclc.org/dsdl/schematron">
          <include href="common.sch"/>
        </schema>
      SCH
      ruleset = Lutaml::Xsd::Validation::SchematronRuleset.load(main)
      expect(ruleset.patterns.map(&:id)).to include("included")

      config = Lutaml::Xsd::Validation::ValidationConfiguration.new(
        "validation" => {
          "features" => { "engine_validation" => false },
          "schematron" => { "rulesets" => [main] },
        },
      )
      result = Lutaml::Xsd::Validation::ValidationJob.new(
        xml_content: "<doc/>", repository: repository,
        rule_registry: Lutaml::Xsd::Validation::RuleRegistry.default(config),
        config: config
      ).execute
      expect(result.errors.map { |e| e.context[:schematron_id] })
        .to include("inc-req")
    end
  end

  it "renders diagnostics and value-of/name message templates" do
    ruleset_xml = <<~SCH
      <schema xmlns="http://purl.oclc.org/dsdl/schematron">
        <diagnostics>
          <diagnostic id="d1">Value '<value-of select="@x"/>' at <name/></diagnostic>
        </diagnostics>
        <pattern id="p">
          <rule context="doc">
            <assert id="a1" test="@x = 'ok'" diagnostics="d1">Bad value</assert>
            <assert id="a2" test="false()">got <value-of select="@x"/> in <name/></assert>
          </rule>
        </pattern>
      </schema>
    SCH
    result = validate_ruleset(ruleset_xml, '<doc x="bad"/>')
    by_id = result.errors.group_by { |e| e.context[:schematron_id] }
    expect(by_id["a1"].first.message).to include("Bad value")
    expect(by_id["a1"].first.message).to include("Value 'bad' at doc")
    expect(by_id["a2"].first.message).to eq("got bad in doc")
  end

  it "records unsupported expressions as informational findings without false failures" do
    ruleset_xml = <<~SCH
      <schema xmlns="http://purl.oclc.org/dsdl/schematron">
        <pattern id="p">
          <rule context="doc">
            <assert id="unsupported" test="current-group() = 'x'">never</assert>
          </rule>
        </pattern>
      </schema>
    SCH
    result = validate_ruleset(ruleset_xml, "<doc/>")
    expect(result.valid?).to be(true)
    expect(result.infos.map(&:code)).to include("schematron_unsupported")
  end

  it "loads and evaluates the real metanorma OIML and EVS STS rulesets" do
    oiml = Lutaml::Xsd::Validation::SchematronRuleset.load(
      File.join(__dir__, "..", "..", "..", "fixtures", "schematron",
                "oiml-sts.sch"),
    )
    evs = Lutaml::Xsd::Validation::SchematronRuleset.load(
      File.join(__dir__, "..", "..", "..", "fixtures", "schematron",
                "evs-sts.sch"),
    )
    expect(oiml.patterns).not_to be_empty
    expect(evs.patterns).not_to be_empty

    # Evaluate OIML against an empty standard: processing-meta etc. fire.
    config = Lutaml::Xsd::Validation::ValidationConfiguration.new(
      "validation" => {
        "features" => { "engine_validation" => false },
        "schematron" => {
          "rulesets" => [
            File.join(__dir__, "..", "..", "..", "fixtures", "schematron",
                      "oiml-sts.sch"),
          ],
        },
      },
    )
    result = Lutaml::Xsd::Validation::ValidationJob.new(
      xml_content: "<other/>", repository: repository,
      rule_registry: Lutaml::Xsd::Validation::RuleRegistry.default(config),
      config: config
    ).execute
    ids = result.errors.map { |e| e.context[:schematron_id] }
    expect(ids).to include("oiml-x999-root-element")
  end
end
