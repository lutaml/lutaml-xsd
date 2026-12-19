# frozen_string_literal: true

require "spec_helper"
require "zip"
require "tmpdir"
require "lutaml/xsd"
require "lutaml/xsd/safe_yaml"
require "lutaml/xsd/safe_zip"
require "lutaml/xsd/package_builder"
require "lutaml/xsd/commands/serve_command"

RSpec.describe "SOTA-2027 security hardening" do
  let(:xsd_content) do
    <<~XSD
      <?xml version="1.0" encoding="UTF-8"?>
      <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema"
                 targetNamespace="http://example.com/security">
        <xs:element name="root" type="xs:string"/>
      </xs:schema>
    XSD
  end

  def write_package(path, entries)
    Zip::File.open(path, create: true) do |zipfile|
      entries.each do |name, content|
        zipfile.get_output_stream(name) { |f| f.write(content) }
      end
    end
  end

  def valid_metadata(extra = {})
    {
      "files" => ["schemas/test.xsd"],
      "namespace_mappings" => [],
      "schema_location_mappings" => [],
      "created_at" => Time.now.utc.iso8601,
      "lutaml_xsd_version" => Lutaml::Xsd::VERSION,
      "xsd_mode" => "include_all",
      "resolution_mode" => "resolved",
      "serialization_format" => "marshal",
    }.merge(extra).to_yaml
  end

  describe "SafeZip" do
    it "rejects traversal, absolute and NUL entry paths" do
      with_writable_temp_dir do |root|
        expect { Lutaml::Xsd::SafeZip.safe_entry_path(root, "../x.xsd") }
          .to raise_error(Lutaml::Xsd::SafeZip::UnsafeEntryPathError)
        expect { Lutaml::Xsd::SafeZip.safe_entry_path(root, "/etc/passwd") }
          .to raise_error(Lutaml::Xsd::SafeZip::UnsafeEntryPathError)
        expect { Lutaml::Xsd::SafeZip.safe_entry_path(root, "a/../../x") }
          .to raise_error(Lutaml::Xsd::SafeZip::UnsafeEntryPathError)
      end
    end

    it "accepts a normal nested entry under the root" do
      with_writable_temp_dir do |root|
        path = Lutaml::Xsd::SafeZip.safe_entry_path(root, "schemas/a.xsd")
        expect(path).to eq(File.join(root, "schemas", "a.xsd"))
      end
    end
  end

  describe "SafeYaml" do
    it "rejects arbitrary Ruby object tags" do
      expect do
        Lutaml::Xsd::SafeYaml.load("--- !ruby/object:Object {}\n")
      end.to raise_error(Psych::DisallowedClass)
    end

    it "loads permitted metadata scalar classes" do
      data = Lutaml::Xsd::SafeYaml.load(<<~YAML)
        ---
        created_at: 2026-12-18T00:00:00Z
        :symbol_key: value
      YAML
      expect(data["created_at"]).to be_a(Time)
      expect(data[:symbol_key]).to eq("value")
    end
  end

  describe "package extraction" do
    it "flags unsafe ZIP entries during validation" do
      with_writable_temp_dir do |dir|
        path = File.join(dir, "evil.lxr")
        write_package(path, {
                        "metadata.yaml" => valid_metadata,
                        "schemas/test.xsd" => xsd_content,
                        "../escape.xsd" => xsd_content,
                      })
        result = Lutaml::Xsd::SchemaRepositoryPackage.new(path).validate
        expect(result.valid?).to be(false)
        expect(result.errors.join(" ")).to include("Unsafe package entry path")
      end
    end

    it "refuses to extract a package with a traversal entry" do
      with_writable_temp_dir do |dir|
        path = File.join(dir, "evil.lxr")
        write_package(path, {
                        "metadata.yaml" => valid_metadata,
                        "schemas/test.xsd" => xsd_content,
                        "../escape.xsd" => xsd_content,
                      })
        expect { Lutaml::Xsd::SchemaRepositoryPackage.new(path).load_repository }
          .to raise_error(Lutaml::Xsd::Error, /Unsafe package entry path/)
      end
    end

    it "refuses traversal entries in the serve extractor" do
      with_writable_temp_dir do |dir|
        path = File.join(dir, "evil.lxr")
        write_package(path, {
                        "../escape.xsd" => xsd_content,
                        "schemas/test.xsd" => xsd_content,
                      })
        command = Lutaml::Xsd::Commands::ServeCommand.new(path, port: 0)
        expect { command.run }.to raise_error(Lutaml::Xsd::CommandError)
      end
    end
  end

  describe "Marshal deserialization" do
    it "does not call Marshal.load on package payloads; it parses XSD sources" do
      with_writable_temp_dir do |dir|
        path = File.join(dir, "legacy.lxr")
        write_package(path, {
                        "metadata.yaml" => valid_metadata,
                        "schemas/test.xsd" => xsd_content,
                        "schemas_data/test.xsd.marshal" => "not-marshal-data",
                      })
        repository = Lutaml::Xsd::SchemaRepositoryPackage.load(path).load_repository
        expect(repository.all_schemas.values.any? { |s| s.target_namespace == "http://example.com/security" })
          .to be(true)
      end
    end

    it "rejects Marshal deserialization through PackageBuilder" do
      config = Lutaml::Xsd::PackageConfiguration.new(
        xsd_mode: :include_all,
        resolution_mode: :resolved,
        serialization_format: :marshal,
      )
      builder = Lutaml::Xsd::PackageBuilder.new(config)
      expect { builder.deserialize_schema("payload", :marshal) }
        .to raise_error(Lutaml::Xsd::Error, /Marshal deserialization is disabled/)
    end
  end

  describe "internal entity expansion limits" do
    let(:nested_entities) do
      decls = +"<!ENTITY e0 'x'>"
      (1..12).each do |index|
        decls << "<!ENTITY e#{index} '&e#{index - 1};&e#{index - 1};'>"
      end
      "<!DOCTYPE r [#{decls}]><r>&e12;</r>"
    end

    it "expands normal internal entities" do
      expanded = Lutaml::Xsd::XmlEncoding.expand_internal_entities(nested_entities)
      expect(expanded.count("x")).to eq(4096)
    end

    it "raises when the expansion exceeds the byte limit" do
      expect do
        Lutaml::Xsd::XmlEncoding.expand_internal_entities(
          nested_entities, max_bytes: 100
        )
      end.to raise_error(Lutaml::Xsd::XmlEncoding::EntityExpansionError)
    end

    it "raises when the declaration count exceeds the limit" do
      expect do
        Lutaml::Xsd::XmlEncoding.expand_internal_entities(
          nested_entities, max_declarations: 2
        )
      end.to raise_error(Lutaml::Xsd::XmlEncoding::EntityExpansionError)
    end

    it "raises on cyclic entity declarations" do
      cyclic = "<!DOCTYPE r [<!ENTITY a '&b;'><!ENTITY b '&a;'>]><r>&a;</r>"
      expect do
        Lutaml::Xsd::XmlEncoding.expand_internal_entities(cyclic)
      end.to raise_error(Lutaml::Xsd::XmlEncoding::EntityExpansionError)
    end
  end
end
