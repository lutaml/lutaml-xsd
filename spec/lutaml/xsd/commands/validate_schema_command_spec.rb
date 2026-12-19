# frozen_string_literal: true

require "spec_helper"
require "json"
require "yaml"
require "stringio"
require "tmpdir"

RSpec.describe Lutaml::Xsd::Commands::ValidateSchemaCommand do
  let(:valid_schema) do
    <<~XSD
      <?xml version="1.0" encoding="UTF-8"?>
      <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema"
                 targetNamespace="http://example.com/test">
        <xs:element name="root" type="xs:string"/>
      </xs:schema>
    XSD
  end

  let(:xsd_1_1_schema) do
    <<~XSD
      <?xml version="1.0" encoding="UTF-8"?>
      <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema">
        <xs:element name="root">
          <xs:complexType>
            <xs:assert test="true()"/>
          </xs:complexType>
        </xs:element>
      </xs:schema>
    XSD
  end

  let(:wrong_namespace_schema) do
    <<~XSD
      <?xml version="1.0" encoding="UTF-8"?>
      <xs:schema xmlns:xs="http://example.com/wrong"/>
    XSD
  end

  def capture_stdout
    original = $stdout
    $stdout = StringIO.new
    yield
    $stdout.string
  ensure
    $stdout = original
  end

  around do |example|
    Dir.mktmpdir("validate-schema-spec") do |dir|
      @dir = dir
      example.run
    end
  end

  def write_schema(name, content)
    path = File.join(@dir, name)
    File.write(path, content)
    path
  end

  it "reports valid schemas in text format" do
    path = write_schema("valid.xsd", valid_schema)
    output = capture_stdout do
      described_class.new([path], verbose: false).run
    end

    expect(output).to include("✓ #{path}")
    expect(output).to include("Total: 1")
    expect(output).to include("Valid: 1")
    expect(output).to include("Invalid: 0")
  end

  it "includes the detected version in verbose text output" do
    path = write_schema("valid.xsd", valid_schema)
    output = capture_stdout do
      described_class.new([path], verbose: true).run
    end

    expect(output).to include("✓ #{path} (XSD 1.0)")
  end

  it "reports invalid schemas and exits with status 1" do
    path = write_schema("invalid.xsd", wrong_namespace_schema)
    output = capture_stdout do
      expect { described_class.new([path], verbose: false).run }
        .to raise_error(SystemExit) { |error| expect(error.status).to eq(1) }
    end

    expect(output).to include("✗ #{path}")
    expect(output).to include("Error: Not a valid XSD schema")
    expect(output).to include("Invalid: 1")
  end

  it "rejects XSD 1.1 schemas under the default 1.0 version" do
    path = write_schema("v11.xsd", xsd_1_1_schema)
    command = described_class.new([path], version: "1.0", verbose: false)

    expect { capture_stdout { command.run } }
      .to raise_error(SystemExit) { |error| expect(error.status).to eq(1) }
  end

  it "validates XSD 1.1 schemas when requested" do
    path = write_schema("v11.xsd", xsd_1_1_schema)
    output = capture_stdout do
      described_class.new([path], version: "1.1", verbose: true).run
    end

    expect(output).to include("(XSD 1.1)")
    expect(output).to include("Valid: 1")
  end

  it "outputs machine-readable JSON with verbose version data" do
    valid_path = write_schema("valid.xsd", valid_schema)
    invalid_path = write_schema("invalid.xsd", wrong_namespace_schema)
    output = capture_stdout do
      expect do
        described_class.new([valid_path, invalid_path],
                            verbose: true, format: "json").run
      end.to raise_error(SystemExit)
    end
    report = JSON.parse(output)

    expect(report["summary"]).to eq(
      "total" => 2, "valid" => 1, "invalid" => 1,
    )
    expect(report["results"].first).to include(
      "file" => valid_path, "valid" => true, "detected_version" => "1.0",
    )
    expect(report["results"].last).to include(
      "file" => invalid_path, "valid" => false,
    )
  end

  it "outputs YAML" do
    path = write_schema("valid.xsd", valid_schema)
    output = capture_stdout do
      described_class.new([path], format: "yaml").run
    end
    report = YAML.safe_load(output)

    expect(report["summary"]).to eq(
      "total" => 1, "valid" => 1, "invalid" => 0,
    )
  end

  it "expands glob patterns to matching files" do
    write_schema("a.xsd", valid_schema)
    write_schema("b.xsd", valid_schema)
    pattern = File.join(@dir, "*.xsd")
    output = capture_stdout do
      described_class.new([pattern], verbose: false).run
    end

    expect(output).to include("Total: 2")
    expect(output).to include("Valid: 2")
  end

  it "reports missing files as invalid" do
    missing = File.join(@dir, "missing.xsd")
    output = capture_stdout do
      expect { described_class.new([missing], verbose: false).run }
        .to raise_error(SystemExit)
    end

    expect(output).to include("✗ #{missing}")
    expect(output).to include("File not found")
  end

  it "rejects unsupported versions" do
    path = write_schema("valid.xsd", valid_schema)
    expect do
      capture_stdout do
        expect { described_class.new([path], version: "2.0").run }
          .to raise_error(SystemExit)
      end
    end.to output(/Invalid XSD version/).to_stderr
  end

  it "is registered as a CLI command" do
    expect(Lutaml::Xsd::Cli.all_commands).to include("validate_schema")
  end
end
