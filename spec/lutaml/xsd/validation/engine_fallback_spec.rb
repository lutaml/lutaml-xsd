# frozen_string_literal: true

require "spec_helper"
require "moxml"
require "lutaml/xsd/validation/engine_context"
require "lutaml/xsd/validation/validation_job"
require "lutaml/xsd/validation/rule_registry"

RSpec.describe "engine validation fallback" do
  let(:rexml_context) { Moxml::Context.new(:rexml) }
  let(:config) { Lutaml::Xsd::Validation::ValidationConfiguration.new }
  let(:rule_registry) { Lutaml::Xsd::Validation::RuleRegistry.new(config) }

  let(:xsd_xml) do
    <<~XML
      <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
        <xs:element name="date" type="xs:date"/>
      </xs:schema>
    XML
  end
  let(:schema) { Lutaml::Xml::Schema::Xsd.parse(xsd_xml) }
  let(:repository) do
    Class.new do
      def initialize(schemas)
        @schemas = schemas
      end

      def all_schemas
        @schemas
      end
    end.new({ "http://example.com/test" => schema })
  end

  it "reports no engine support on REXML (no engine validator)" do
    expect(Lutaml::Xsd::Validation::EngineContext.xsd_supported?(rexml_context))
      .to be(false)
    expect(
      Lutaml::Xsd::Validation::EngineContext.compile(
        repository, context: rexml_context
      ),
    ).to be_nil
  end

  it "runs a validation job without engine findings when no schema compiles" do
    empty_repository = Class.new do
      def all_schemas
        {}
      end
    end.new
    job = Lutaml::Xsd::Validation::ValidationJob.new(
      xml_content: "<date>not-a-date</date>",
      repository: empty_repository,
      rule_registry: rule_registry,
      config: config,
    )

    result = job.execute

    codes = result.errors.map(&:code) + result.warnings.map(&:code)
    expect(codes).not_to include("engine_validation")
    expect(codes).not_to include("engine_validation_unavailable")
  end

  it "keeps the job's engine inert when schemas fail to compile" do
    broken_repository = Class.new do
      def all_schemas
        { "http://example.com/broken" => "not-a-schema-object" }
      end
    end.new
    job = Lutaml::Xsd::Validation::ValidationJob.new(
      xml_content: "<date>not-a-date</date>",
      repository: broken_repository,
      rule_registry: rule_registry,
      config: config,
    )

    result = job.execute

    codes = result.errors.map(&:code) + result.warnings.map(&:code)
    expect(codes).not_to include("engine_validation")
    expect(codes).not_to include("engine_validation_unavailable")
  end

  it "keeps the engine inert for a schema the engine refuses to compile",
     if: Lutaml::Xsd::Validation::EngineContext
       .xsd_supported?(Moxml::Context.new) do
    ambiguous_xsd = <<~XML
      <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
        <xs:element name="r">
          <xs:complexType>
            <xs:choice>
              <xs:element name="a"/>
              <xs:element name="a"/>
            </xs:choice>
          </xs:complexType>
        </xs:element>
      </xs:schema>
    XML
    ambiguous_schema = Lutaml::Xml::Schema::Xsd.parse(ambiguous_xsd)
    ambiguous_repository = Class.new do
      def initialize(schema)
        @schema = schema
      end

      def all_schemas
        { nil => @schema }
      end
    end.new(ambiguous_schema)

    context = Lutaml::Xsd::Validation::EngineContext.compile(
      ambiguous_repository,
    )

    expect(context.supported?).to be(false)
    job = Lutaml::Xsd::Validation::ValidationJob.new(
      xml_content: "<r><a/></r>",
      repository: ambiguous_repository,
      rule_registry: rule_registry,
      config: config,
    )
    result = job.execute
    expect(result.valid?).to be(true)
    expect(result.errors.map(&:code)).not_to include("engine_validation")
  end
end
