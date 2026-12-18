# frozen_string_literal: true

require "spec_helper"
require "lutaml/xsd"
require "lutaml/xsd/validation/validation_job"
require "lutaml/xsd/validation/rule_registry"
require "lutaml/xsd/validation/engine_context"
require "lutaml/xsd/validation/schema_definition_resolver"
require "lutaml/xsd/validation/rules/assertion_validation_rule"
require "lutaml/xsd/validation/xml_navigator"

RSpec.describe "SOTA-2027 XSD 1.1 assertion evaluation without engine" do
  let(:assert_schema_source) do
    <<~XSD
      <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
        <xs:element name="a">
          <xs:complexType>
            <xs:simpleContent>
              <xs:extension base="xs:int">
                <xs:assert test=". gt 0"/>
              </xs:extension>
            </xs:simpleContent>
          </xs:complexType>
        </xs:element>
      </xs:schema>
    XSD
  end

  let(:simple_facet_schema_source) do
    <<~XSD
      <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
        <xs:element name="n">
          <xs:simpleType>
            <xs:restriction base="xs:int">
              <xs:assertion test="$value gt 0"/>
            </xs:restriction>
          </xs:simpleType>
        </xs:element>
      </xs:schema>
    XSD
  end

  def repository_for(xsd_source)
    schema = Lutaml::Xml::Schema::Xsd.parse(xsd_source, location: "spec.xsd")
    repo = Class.new(Lutaml::Xsd::SchemaRepository) do
      def initialize(schemas)
        super()
        @fixture_schemas = schemas
      end

      def all_schemas
        @fixture_schemas
      end
    end.new({ schema.target_namespace.to_s => schema })
    [repo, schema]
  end

  def validate(xsd_source, xml, engine_validation: false)
    repo, = repository_for(xsd_source)
    config = Lutaml::Xsd::Validation::ValidationConfiguration.new(
      "validation" => {
        "schema_version" => "1.1",
        "features" => { "engine_validation" => engine_validation },
      },
    )
    Lutaml::Xsd::Validation::ValidationJob.new(
      xml_content: xml,
      repository: repo,
      rule_registry: Lutaml::Xsd::Validation::RuleRegistry.default(config),
      config: config,
    ).execute
  end

  it "rejects a violating xs:assert with engine validation off" do
    result = validate(assert_schema_source, "<a>-1</a>")

    expect(result.valid?).to be(false)
    expect(result.errors.map(&:code)).to include("assertion_failed")
  end

  it "accepts a conforming xs:assert with engine validation off" do
    result = validate(assert_schema_source, "<a>5</a>")

    expect(result.valid?).to be(true)
  end

  it "rejects a violating xs:assertion simple-type facet with engine off" do
    result = validate(simple_facet_schema_source, "<n>-3</n>")

    expect(result.valid?).to be(false)
    expect(result.errors.map(&:code)).to include("assertion_failed")
  end

  it "accepts a conforming xs:assertion simple-type facet with engine off" do
    result = validate(simple_facet_schema_source, "<n>3</n>")

    expect(result.valid?).to be(true)
  end

  it "evaluates common assertion XPath forms" do
    schema_source = <<~XSD
      <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
        <xs:element name="a">
          <xs:complexType>
            <xs:sequence/>
            <xs:attribute name="x" use="required"/>
            <xs:assert test="@x > 300"/>
            <xs:assert test=". = (1 to 10, 20, 30)"/>
          </xs:complexType>
        </xs:element>
      </xs:schema>
    XSD

    expect(validate(schema_source, '<a x="400">20</a>').errors.map(&:code))
      .not_to include("assertion_failed")
    expect(validate(schema_source, '<a x="100">20</a>').errors.map(&:code))
      .to include("assertion_failed")
  end

  it "fails closed when no engine is available and the expression is unsupported" do
    schema_source = <<~XSD
      <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
        <xs:element name="a">
          <xs:complexType>
            <xs:simpleContent>
              <xs:extension base="xs:string">
                <xs:assert test="matches(., '^a')"/>
              </xs:extension>
            </xs:simpleContent>
          </xs:complexType>
        </xs:element>
      </xs:schema>
    XSD

    result = validate(schema_source, "<a>b</a>")

    expect(result.valid?).to be(false)
    expect(result.errors.map(&:code))
      .to include("assertion_evaluation_unavailable")
  end

  it "evaluates assertions when the adapter has no capable XSD engine" do
    repo, schema = repository_for(assert_schema_source)
    declaration = schema.element.find { |e| e.name == "a" }
    navigator = Lutaml::Xsd::Validation::XmlNavigator.new("<a>-1</a>")
    root = navigator.document.root_element
    resolver = Lutaml::Xsd::Validation::SchemaDefinitionResolver.new(repo)
    resolver.schema_version = "1.1"
    config = Lutaml::Xsd::Validation::ValidationConfiguration.new

    [
      Moxml::Context.new(:nokogiri),
      Moxml::Context.new(:rexml),
    ].each do |context|
      engine = Lutaml::Xsd::Validation::EngineContext.compile(
        repo, context: context
      )
      expect(engine.nil? || !engine.supported?).to be(true)

      collector = Lutaml::Xsd::Validation::ResultCollector.new(config)
      rule = Lutaml::Xsd::Validation::Rules::AssertionValidationRule.new(
        engine_context: engine,
      )
      rule.validate(root, declaration, collector, repository: resolver)
      expect(collector.errors.map(&:code)).to include("assertion_failed")
    end
  end
end
