# frozen_string_literal: true

require "spec_helper"
require "lutaml/xsd"
require "lutaml/xsd/validation/validator"

RSpec.describe "compiled engine context caching" do
  let(:xsd_source) do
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

  let(:repository) do
    schema = Lutaml::Xml::Schema::Xsd.parse(xsd_source, location: "a.xsd")
    Class.new(Lutaml::Xsd::SchemaRepository) do
      def initialize(schemas)
        super()
        @fixture_schemas = schemas
      end

      def all_schemas
        @fixture_schemas
      end
    end.new({ "a.xsd" => schema })
  end

  let(:config) do
    {
      "validation" => {
        "schema_version" => "1.1",
        "features" => { "engine_validation" => true },
      },
    }
  end

  it "reuses a compiled engine context across validate calls" do
    validator = Lutaml::Xsd::Validation::Validator.new(repository, config: config)

    first = validator.validate("<a>-1</a>")
    second = validator.validate("<a>-1</a>")

    expect(first.valid?).to be(false)
    expect(second.valid?).to be(false)
    expect(second.errors.map(&:code)).to include("engine_validation")
    validator.close
    third = validator.validate("<a>-1</a>")
    expect(third.valid?).to be(false)
    expect(third.errors.map(&:code)).to include("engine_validation")
  end

  it "uses a caller-provided engine context without releasing it" do
    schema = repository.all_schemas["a.xsd"]
    context = Lutaml::Xsd::Validation::EngineContext.compile(repository)
    expect(context.supported?).to be(true)
    config_obj = Lutaml::Xsd::Validation::ValidationConfiguration.new(config)
    job = Lutaml::Xsd::Validation::ValidationJob.new(
      xml_content: "<a>-1</a>",
      repository: repository,
      rule_registry: Lutaml::Xsd::Validation::RuleRegistry.default(config_obj),
      config: config_obj,
      engine_context: context,
    )
    result = job.execute
    expect(result.valid?).to be(false)
    expect(context.findings_for("<a>-1</a>").map(&:message))
      .to include(a_string_including("assert"))
    context.release
    expect(schema).not_to be_nil
  end
end
