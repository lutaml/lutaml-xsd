# frozen_string_literal: true

require "spec_helper"
require "zip"
require "tmpdir"
require "lutaml/xsd/safe_zip"

# Deterministic property/regression seeds for the untrusted-input paths:
# internal entity expansion, ZIP entry paths, package loading, and XSD
# schema-document validation. No external fuzzer is required; each seed
# reproduces the same inputs in every run.
RSpec.describe "Fuzz regression seeds" do
  seeds = [1, 7, 42, 1337, 20_261_219].freeze
  safe_parts = %w[a b c d schemas xsd nested dir].freeze
  unsafe_parts = ["..", ".", "", "/", "\\", "C:", "\0"].freeze

  let(:xsd_content) do
    <<~XSD
      <?xml version="1.0" encoding="UTF-8"?>
      <xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema"
                 targetNamespace="http://example.com/fuzz">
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

  def valid_metadata
    {
      "files" => ["schemas/test.xsd"],
      "namespace_mappings" => [],
      "schema_location_mappings" => [],
      "created_at" => Time.now.utc.iso8601,
      "lutaml_xsd_version" => Lutaml::Xsd::VERSION,
      "xsd_mode" => "include_all",
      "resolution_mode" => "resolved",
      "serialization_format" => "parse",
    }.to_yaml
  end

  describe "internal entity expansion" do
    seeds.each do |seed|
      it "bounds generated nested entity declarations (seed #{seed})" do
        rng = Random.new(seed)
        depth = rng.rand(4..14)
        decls = +"<!ENTITY e0 'x'>"
        (1..depth).each do |index|
          suffix = "&e#{index - 1};" * rng.rand(1..3)
          decls << "<!ENTITY e#{index} '#{suffix}'>"
        end
        text = "<!DOCTYPE r [#{decls}]><r>&e#{depth};</r>"
        limit = 5_000 + rng.rand(0..5_000)

        budget_error = Lutaml::Xsd::XmlEncoding::EntityExpansionError
        begin
          expanded = Lutaml::Xsd::XmlEncoding.expand_internal_entities(
            text, max_bytes: limit, max_replacements: 100_000
          )
          expect(expanded.bytesize).to be <= limit
        rescue budget_error
          expect(true).to be(true)
        end
      end

      it "rejects oversized declaration sets (seed #{seed})" do
        rng = Random.new(seed)
        count = rng.rand(8..15)
        decls = Array.new(count) do |index|
          "<!ENTITY e#{index} 'v'>"
        end.join
        text = "<!DOCTYPE r [#{decls}]><r>&e0;</r>"

        expect do
          Lutaml::Xsd::XmlEncoding.expand_internal_entities(
            text, max_declarations: count - 2
          )
        end.to raise_error(Lutaml::Xsd::XmlEncoding::EntityExpansionError)
      end
    end
  end

  describe "ZIP entry paths" do
    seeds.each do |seed|
      it "classifies generated entry names safely (seed #{seed})" do
        with_writable_temp_dir do |root|
          rng = Random.new(seed)
          30.times do
            unsafe = rng.rand < 0.5
            parts = if unsafe
                      Array.new(rng.rand(1..4)) do
                        [unsafe_parts.sample(random: rng),
                         safe_parts.sample(random: rng)].join
                      end
                    else
                      Array.new(rng.rand(1..4)) do
                        safe_parts.sample(random: rng)
                      end
                    end
            name = parts.join("/")
            next if name.empty?

            normalized = name.tr("\\", "/")
            expected_safe = !name.include?("\0") &&
              !normalized.start_with?("/") &&
              !normalized.match?(/\A[A-Za-z]:/) &&
              !normalized.split("/").include?("..")

            if expected_safe
              path = Lutaml::Xsd::SafeZip.safe_entry_path(root, name)
              expect(File.expand_path(path))
                .to start_with("#{File.expand_path(root)}#{File::SEPARATOR}")
            else
              expect do
                Lutaml::Xsd::SafeZip.safe_entry_path(root, name)
              end.to raise_error(Lutaml::Xsd::SafeZip::UnsafeEntryPathError)
            end
          end
        end
      end
    end
  end

  describe "package entries" do
    seeds.first(3).each do |seed|
      it "flags unsafe generated ZIP entries without escaping extraction (seed #{seed})" do
        rng = Random.new(seed)
        unsafe_names = [
          "../escape_#{seed}.xsd",
          "schemas/../../escape_#{seed}.xsd",
          "/tmp/escape_#{seed}.xsd",
        ]
        name = rng.rand < 0.5 ? unsafe_names.sample(random: rng) : "schemas/test.xsd"

        with_writable_temp_dir do |dir|
          package_path = File.join(dir, "fuzz.lxr")
          entries = {
            "metadata.yaml" => valid_metadata,
            "schemas/test.xsd" => xsd_content,
          }
          entries[name] = xsd_content if name != "schemas/test.xsd"
          write_package(package_path, entries)

          result = Lutaml::Xsd::SchemaRepositoryPackage.new(package_path).validate
          if name == "schemas/test.xsd"
            expect(result.valid?).to be(true)
          else
            expect(result.valid?).to be(false)
            expect(result.errors.join(" ")).to include("Unsafe package entry path")
            expect do
              Lutaml::Xsd::SchemaRepositoryPackage.new(package_path)
                .load_repository
            end.to raise_error(Lutaml::Xsd::Error, /Unsafe package entry path/)
          end
          expect(File.exist?(File.join(dir, "escape_#{seed}.xsd"))).to be(false)
        end
      end
    end
  end

  describe "schema-document validation" do
    seeds.each do |seed|
      it "raises only SchemaValidationError for mutated documents (seed #{seed})" do
        rng = Random.new(seed)
        mutations = [
          xsd_content[0, rng.rand(1...xsd_content.length)],
          xsd_content.sub("s:schema", "s:notSchema"),
          xsd_content.sub("http://www.w3.org/2001/XMLSchema",
                          "http://example.com/wrong"),
          xsd_content.gsub("<", "&"),
          "#{xsd_content}<unclosed>",
        ]
        mutations.each do |document|
          validator = Lutaml::Xsd::SchemaValidator.new
          begin
            expect(validator.validate(document)).to be(true)
          rescue Lutaml::Xsd::SchemaValidationError
            expect(true).to be(true)
          end
        end
      end
    end
  end
end
