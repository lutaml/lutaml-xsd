# frozen_string_literal: true

require "spec_helper"

RSpec.describe "Documentation and metadata consistency" do
  let(:root) { File.expand_path("../../..", __dir__) }

  def read_doc(path)
    File.read(File.join(root, path))
  end

  def cli_commands
    Lutaml::Xsd::Cli.all_commands.keys.map { |name| name.tr("_", "-") }
  end

  it "points gemspec metadata at the lutaml-xsd repository" do
    spec = Gem::Specification.load(File.join(root, "lutaml-xsd.gemspec"))

    expect(spec.homepage).to eq("https://github.com/lutaml/lutaml-xsd")
    expect(spec.metadata["homepage_uri"]).to eq(spec.homepage)
    expect(spec.metadata["source_code_uri"]).to eq(spec.homepage)
  end

  it "documents only real top-level CLI commands" do
    known = cli_commands + ["help"]
    %w[README.adoc docs/CLI.adoc].each do |path|
      tokens = read_doc(path).scan(/lutaml-xsd\s+([a-zA-Z][\w-]*)/)
        .flatten.map(&:downcase).uniq - ["cli"]

      expect(tokens - known).to eq([]),
                                "#{path} references unknown commands: " \
                                "#{(tokens - known).join(', ')}"
    end
  end

  it "documents the current command surface" do
    cli_doc = read_doc("docs/CLI.adoc")

    %w[validate-schema model serve spa pkg build xml].each do |command|
      expect(cli_doc).to include("lutaml-xsd #{command}")
      expect(cli_commands).to include(command)
    end
  end

  it "does not retain stale command names in current docs" do
    %w[
      README.adoc docs/CLI.adoc docs/CONFORMANCE.adoc docs/INDEX.adoc
      docs/URL_FETCHING.adoc docs/quick-reference/cli-commands-cheatsheet.adoc
    ].each do |path|
      content = read_doc(path)
      expect(content).not_to include("lutaml-xsd pkg build")
      expect(content).not_to include("lutaml-xsd package validate")
      expect(content).not_to include("Latest version: 1.1.3")
      expect(content).not_to include("42/42")
    end
  end

  it "supports the documented schema-validation example files" do
    schemas = File.join(root, "examples/05-schema-validation/schemas")
    valid = %w[
      valid_schema.xsd valid_xsd_1_0.xsd valid_xsd_1_1_assertions.xsd
      xsd11_schema.xsd
    ]
    valid.each do |name|
      content = File.read(File.join(schemas, name))
      version = Lutaml::Xsd::SchemaValidator.detect_version(content)
      validator = Lutaml::Xsd::SchemaValidator.new(version: version)
      expect(validator.validate(content)).to be(true)
    end

    invalid = %w[
      invalid_wrong_namespace.xsd invalid_no_namespace.xsd
      invalid_non_schema.xsd invalid_wrong_root.xsd invalid_syntax.xsd
    ]
    invalid.each do |name|
      content = File.read(File.join(schemas, name))
      validator = Lutaml::Xsd::SchemaValidator.new
      expect { validator.validate(content) }
        .to raise_error(Lutaml::Xsd::SchemaValidationError)
    end
  end
end
